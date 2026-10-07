defmodule RealinvoiceCloudWeb.Api.SyncPullController do
  @moduledoc """
  `GET /api/sync/pull?cursor=…&limit=…` — what a desk should learn from the
  back office since its last pull. See `RealinvoiceCloud.Connectivity.Outbound`.
  """
  use RealinvoiceCloudWeb, :controller

  alias RealinvoiceCloud.Connectivity.Outbound

  def index(conn, params) do
    node = conn.assigns.sync_node
    limit = parse_limit(params["limit"])

    case Outbound.changes(node, params["cursor"], limit) do
      {:ok, page} ->
        json(conn, %{
          desk: %{
            name: node.name,
            status: node.status,
            signing_mode: node.signing_mode,
            token_expires_at: node.token_expires_at,
            previous_credentials_valid_until: node.previous_valid_until
          },
          changes: page.changes,
          next_cursor: page.next_cursor,
          has_more: page.has_more
        })

      {:error, :bad_cursor} ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          error: "bad_cursor",
          detail: "send back the next_cursor from the previous pull"
        })
    end
  end

  defp parse_limit(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> 500
    end
  end

  defp parse_limit(_), do: 500
end
