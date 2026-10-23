defmodule RealinvoiceCloud.Connectivity.Signature do
  @moduledoc """
  Request signing for desk sync — the exact rules the desktop app implements
  (see `docs/SYNC_PROTOCOL.md`).

  A signed request carries three headers:

    * `x-ri-timestamp` — Unix seconds when the request was made
    * `x-ri-nonce` — 16 to 64 characters of `[A-Za-z0-9_-]`, never reused
    * `x-ri-signature` — lowercase hex HMAC-SHA256, keyed with the desk's
      signing secret, of the canonical string:

          METHOD \\n PATH \\n QUERY \\n TIMESTAMP \\n NONCE \\n hex(SHA-256(body))

  The server rejects a timestamp more than `signature_skew_seconds` from its
  own clock, a nonce it has seen from that desk within `nonce_ttl_seconds`,
  and any signature that does not match — compared in constant time. Because
  the body hash is signed, changing a single byte of the payload in transit
  invalidates the request.
  """

  @nonce_format ~r/^[A-Za-z0-9_-]{16,64}$/

  @doc "The canonical string that is signed."
  def canonical(method, path, query, timestamp, nonce, body) do
    Enum.join(
      [
        String.upcase(method),
        path,
        query || "",
        to_string(timestamp),
        nonce,
        Base.encode16(:crypto.hash(:sha256, body), case: :lower)
      ],
      "\n"
    )
  end

  @doc "Signs a canonical string with a secret."
  def sign(secret, canonical) do
    :hmac |> :crypto.mac(:sha256, secret, canonical) |> Base.encode16(case: :lower)
  end

  @doc """
  Checks the headers' shape and freshness, then the signature against each of
  the candidate secrets (current, and the previous one during a rotation's
  grace period). Returns `:ok` or `{:error, reason}`.
  """
  def verify(
        %{timestamp: ts, nonce: nonce, signature: sig} = req,
        secrets,
        now \\ System.system_time(:second)
      ) do
    skew = config(:signature_skew_seconds, 300)

    with {:ok, ts} <- parse_timestamp(ts),
         :ok <- if(abs(now - ts) <= skew, do: :ok, else: {:error, :stale_timestamp}),
         :ok <-
           if(is_binary(nonce) and Regex.match?(@nonce_format, nonce),
             do: :ok,
             else: {:error, :bad_nonce}
           ),
         :ok <-
           if(is_binary(sig) and byte_size(sig) == 64, do: :ok, else: {:error, :bad_signature}) do
      canonical = canonical(req.method, req.path, req.query, ts, nonce, req.body)

      if Enum.any?(
           secrets,
           &Plug.Crypto.secure_compare(sign(&1, canonical), String.downcase(sig))
         ),
         do: :ok,
         else: {:error, :bad_signature}
    end
  end

  defp parse_timestamp(value) when is_binary(value) do
    case Integer.parse(value) do
      {ts, ""} -> {:ok, ts}
      _ -> {:error, :stale_timestamp}
    end
  end

  defp parse_timestamp(_), do: {:error, :stale_timestamp}

  defp config(key, default),
    do:
      :realinvoice_cloud
      |> Application.get_env(RealinvoiceCloud.Connectivity, [])
      |> Keyword.get(key, default)
end
