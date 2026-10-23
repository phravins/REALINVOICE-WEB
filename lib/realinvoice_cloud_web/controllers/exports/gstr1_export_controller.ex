defmodule RealinvoiceCloudWeb.Exports.Gstr1ExportController do
  @moduledoc """
  CSV downloads of the GST report sections, for the CA's spreadsheet.
  """
  use RealinvoiceCloudWeb, :controller

  plug RealinvoiceCloudWeb.Plugs.RequirePermission, :export

  alias RealinvoiceCloud.Gst.Gstr1

  def gstr1(conn, params) do
    today = Date.utc_today()
    from = parse_date(params["from"], Date.beginning_of_month(today))
    to = parse_date(params["to"], today)
    section = if Gstr1.section?(params["section"]), do: params["section"], else: "summary"

    report = Gstr1.gstr1(from, to, node: params["node"])
    desk = if params["node"] in [nil, ""], do: "all-desks", else: safe(params["node"])

    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> send_download({:binary, Gstr1.csv(report, section)},
      filename: "gstr1-#{section}-#{desk}-#{Date.to_iso8601(from)}-to-#{Date.to_iso8601(to)}.csv",
      content_type: "text/csv"
    )
  end

  defp parse_date(value, default) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> default
    end
  end

  defp parse_date(_value, default), do: default

  # A desk name goes into a filename; keep it to safe characters.
  defp safe(name), do: String.replace(name, ~r/[^A-Za-z0-9_-]/, "_")
end
