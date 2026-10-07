defmodule RealinvoiceCloudWeb.Api.SyncIngestController do
  @moduledoc """
  `POST /api/sync/ingest` — a desk pushing a batch of rows.

  See `RealinvoiceCloud.Connectivity.Ingest` for the payload contract and the
  ingest rules. The desk is whoever authenticated; nothing in the payload can
  claim otherwise.

  Responds `200` with a result per row even when some were rejected — the
  worker needs to know exactly which rows to retry. Only a batch that cannot be
  read at all is a `422`. Each batch is recorded in the audit trail with its
  counts; row contents are never logged.
  """
  use RealinvoiceCloudWeb, :controller

  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Connectivity.Ingest

  require Logger

  def create(conn, params) do
    node = conn.assigns.sync_node
    rows = params["rows"] || []

    if params["store_node_id"] not in [nil, node.name] do
      Logger.info("desk #{node.name} sent a different store_node_id; the authenticated desk wins")
    end

    case Ingest.ingest_batch(node, rows) do
      {:ok, results} ->
        accepted = Enum.count(results, &(&1.status == "accepted"))
        rejected = length(results) - accepted

        Audit.record({:node, node, peer(conn)}, "sync.ingest", node,
          summary: "Received #{length(results)} rows: #{accepted} accepted, #{rejected} rejected",
          changes: %{signed: get_req_header(conn, "x-ri-signature") != []}
        )

        conn
        |> put_status(:ok)
        |> json(%{
          batch: %{
            store_node_id: node.name,
            received: length(results),
            accepted: accepted,
            rejected: rejected
          },
          results: results
        })

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "invalid_batch", detail: reason})
    end
  end

  defp peer(conn) do
    case conn.remote_ip do
      nil -> nil
      ip -> ip |> :inet.ntoa() |> to_string()
    end
  end
end
