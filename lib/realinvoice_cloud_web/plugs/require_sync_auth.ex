defmodule RealinvoiceCloudWeb.Plugs.RequireSyncAuth do
  @moduledoc """
  Guards every desk sync request, in this order:

    1. **HTTPS only** (when `require_https` is set, as in prod). A plain-HTTP
       request is refused with 403 — never redirected, because by the time a
       redirect is sent the credentials have already crossed the wire.
    2. **Token** — `Authorization: Bearer <token>` (or `X-Api-Token`), resolved
       against active, unexpired desks, including a rotated-out token inside
       its grace period. Every failure gets the same 401, so a caller learns
       nothing about why.
    3. **Rate limits** — failed authentications per IP, then requests per desk.
       Over either limit is a 429 with `retry-after`.
    4. **Signature** — required for `signed` desks, checked whenever present
       for `legacy` ones (see `RealinvoiceCloud.Connectivity.Signature`), then
       the nonce is claimed so the request cannot be replayed.

  On success the desk is assigned as `:sync_node`. A legacy desk sending an
  unsigned request is let through with an `x-ri-warning` response header.
  """
  import Plug.Conn

  # Aliased rather than imported bare: `Node` is an Erlang module, and shadowing it
  # inside a plug that does network work is the kind of thing that reads fine and
  # surprises somebody later.
  alias RealinvoiceCloud.Connectivity.Node, as: DeskNode
  alias RealinvoiceCloud.Connectivity.Nodes
  alias RealinvoiceCloud.Connectivity.Nonce
  alias RealinvoiceCloud.Connectivity.RateLimiter
  alias RealinvoiceCloud.Connectivity.Signature
  alias RealinvoiceCloudWeb.Plugs.CacheRawBody

  require Logger

  def init(opts), do: opts

  def call(conn, _opts) do
    with :ok <- check_https(conn),
         {:ok, token} <- extract_token(conn),
         {:ok, node, which} <- authenticate(conn, token),
         :ok <- limit(conn, {:node, node.id}, config(:requests_per_minute, 120)),
         {:ok, conn} <- check_signature(conn, node, which),
         :ok <- check_not_paused(node) do
      conn
      |> assign(:sync_node, Nodes.touch_last_seen(node))
      |> assign(:store_node_id, node.name)
    else
      {:halt, conn} -> conn
      {:reject, status, code, detail} -> reject(conn, status, code, detail)
    end
  end

  # Last, deliberately. A paused desk is a desk in good standing that has been asked to
  # stop sending for now, so it still goes through HTTPS, the token, the rate limit and
  # the signature first — pausing must not become a way to skip any of them. Added to the
  # end of the chain rather than reordering it.
  defp check_not_paused(node) do
    if DeskNode.paused?(node) do
      {:reject, 423, "paused",
       "the back office has paused syncing for this desk; it will resume when somebody " <>
         "turns it back on there"}
    else
      :ok
    end
  end

  defp check_https(conn) do
    https? =
      conn.scheme == :https or
        get_req_header(conn, "x-forwarded-proto") |> List.first() |> Kernel.==("https")

    if https? or not config(:require_https, false),
      do: :ok,
      else: {:reject, 403, "https_required", "sync requests must use HTTPS"}
  end

  defp authenticate(conn, token) do
    case Nodes.authenticate(token) do
      {:ok, node, which} ->
        {:ok, node, which}

      :error ->
        Logger.info("rejected sync request from #{peer(conn)}: no active desk for token")

        case RateLimiter.hit({:auth_failure, peer(conn)}, config(:auth_failures_per_minute, 30)) do
          :ok -> unauthorized()
          {:error, retry} -> {:halt, too_many(conn, retry)}
        end
    end
  end

  defp limit(conn, key, max) do
    case RateLimiter.hit(key, max) do
      :ok -> :ok
      {:error, retry} -> {:halt, too_many(conn, retry)}
    end
  end

  defp check_signature(conn, node, which) do
    headers = %{
      timestamp: header(conn, "x-ri-timestamp"),
      nonce: header(conn, "x-ri-nonce"),
      signature: header(conn, "x-ri-signature")
    }

    signed? = Enum.any?(headers, fn {_k, v} -> v end)

    cond do
      signed? ->
        verify(conn, node, which, headers)

      node.signing_mode == "signed" ->
        {:reject, 401, "signature_required", "this desk must sign every request"}

      true ->
        {:ok,
         put_resp_header(conn, "x-ri-warning", "unsigned request accepted for a legacy desk")}
    end
  end

  defp verify(conn, node, which, headers) do
    request =
      Map.merge(headers, %{
        method: conn.method,
        path: conn.request_path,
        query: conn.query_string,
        body: CacheRawBody.raw_body(conn)
      })

    with {:ok, secret} <- Nodes.signing_secret(node, which),
         :ok <- Signature.verify(request, [secret]),
         :ok <- Nonce.claim(node.id, headers.nonce) do
      {:ok, conn}
    else
      :error ->
        {:reject, 401, "no_signing_secret", "rotate this desk's credentials to enable signing"}

      {:error, :stale_timestamp} ->
        {:reject, 401, "stale_timestamp", "x-ri-timestamp is missing or too far from server time"}

      {:error, :bad_nonce} ->
        {:reject, 401, "bad_nonce", "x-ri-nonce must be 16-64 characters of A-Z a-z 0-9 _ -"}

      {:error, :replayed} ->
        {:reject, 401, "replayed", "this nonce has already been used"}

      {:error, :bad_signature} ->
        {:reject, 401, "bad_signature", "x-ri-signature does not match the request"}
    end
  end

  defp unauthorized do
    {:reject, 401, "unauthorized",
     "present an active billing desk's sync token as `Authorization: Bearer <token>`"}
  end

  defp reject(conn, status, code, detail) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{error: code, detail: detail}))
    |> halt()
  end

  defp too_many(conn, retry_after) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after))
    |> put_resp_content_type("application/json")
    |> send_resp(
      429,
      Jason.encode!(%{error: "rate_limited", detail: "too many requests; retry later"})
    )
    |> halt()
  end

  defp extract_token(conn) do
    bearer =
      case get_req_header(conn, "authorization") do
        ["Bearer " <> token | _] -> String.trim(token)
        ["bearer " <> token | _] -> String.trim(token)
        _ -> ""
      end

    case {bearer, header(conn, "x-api-token") || ""} do
      {"", ""} -> unauthorized()
      {"", token} -> {:ok, token}
      {token, _} -> {:ok, token}
    end
  end

  defp header(conn, name) do
    case get_req_header(conn, name) do
      [value | _] -> String.trim(value)
      [] -> nil
    end
  end

  defp peer(conn) do
    case conn.remote_ip do
      nil -> "unknown"
      ip -> ip |> :inet.ntoa() |> to_string()
    end
  end

  defp config(key, default),
    do:
      :realinvoice_cloud
      |> Application.get_env(RealinvoiceCloud.Connectivity, [])
      |> Keyword.get(key, default)
end
