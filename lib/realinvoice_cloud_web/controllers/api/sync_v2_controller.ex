defmodule RealinvoiceCloudWeb.Api.SyncV2Controller do
  @moduledoc """
  Two-way sync in the desktop app's own format.

    * `POST /api/sync/v2` — a desk pushing its change queue
      (`RealinvoiceCloud.Connectivity.DeskIngest`).
    * `POST /api/sync/v2/pull` — a desk asking what changed after its cursor
      (`RealinvoiceCloud.Connectivity.DeskPull`).

  Both sit behind `RealinvoiceCloudWeb.Plugs.RequireSyncAuth`, exactly like
  v1: the desk is whoever authenticated, never what the body says.

  A push answers `200` with a result per row even when rows were refused: the
  desktop resends a whole batch on any other status, so one bad row must not
  block the rows queued behind it. Only a body that is not a batch is a `422`.
  Each batch goes in the audit trail with its counts; row contents never do.
  """
  use RealinvoiceCloudWeb, :controller

  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Connectivity.{DeskIngest, DeskPull}

  require Logger

  def push(conn, params) do
    node = conn.assigns.sync_node

    if params["node_id"] not in [nil, node.name] do
      Logger.info(
        "desk #{node.name} sent node_id #{inspect(params["node_id"])}; the authenticated desk wins"
      )
    end

    case DeskIngest.push(node, params) do
      {:ok, results} ->
        counts = Enum.frequencies_by(results, & &1.status)

        Audit.record({:node, node, peer(conn)}, "sync.push", node,
          summary: "Received #{length(results)} rows: #{summary(counts)}",
          changes: %{signed: get_req_header(conn, "x-ri-signature") != []}
        )

        json(conn, %{node: node.name, received: length(results), counts: counts, results: results})

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "invalid_batch", detail: reason})
    end
  end

  def pull(conn, params) do
    node = conn.assigns.sync_node
    page = DeskPull.changes(node, integer(params["cursor"]), integer(params["limit"]))
    json(conn, page)
  end

  defp summary(counts) when counts == %{}, do: "none"

  defp summary(counts) do
    counts
    |> Enum.sort()
    |> Enum.map_join(", ", fn {status, n} -> "#{n} #{status}" end)
  end

  defp integer(value) when is_integer(value), do: value

  defp integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp integer(_value), do: nil

  defp peer(conn) do
    case conn.remote_ip do
      nil -> nil
      ip -> ip |> :inet.ntoa() |> to_string()
    end
  end
end
