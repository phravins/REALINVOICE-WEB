defmodule RealinvoiceCloudWeb.Exports.RegisterExportController do
  @moduledoc "CSV and ZIP downloads of the accountant registers, and the owner's backup."
  use RealinvoiceCloudWeb, :controller

  plug RealinvoiceCloudWeb.Plugs.RequirePermission, :export when action in [:register, :all]
  plug RealinvoiceCloudWeb.Plugs.RequirePermission, :backup when action in [:backup]

  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Exports.Backup
  alias RealinvoiceCloud.Exports.Registers

  def register(conn, %{"register" => key} = params) do
    if Registers.register?(key) do
      {from, to} = period(params)
      audit(conn, "export.register", "Exported #{Registers.label(key)} #{from} to #{to}")

      send_file_download(
        conn,
        Registers.csv(key, from, to),
        "#{key}-#{from}-to-#{to}.csv",
        "text/csv"
      )
    else
      conn |> put_status(:not_found) |> text("No such register.")
    end
  end

  def all(conn, params) do
    {from, to} = period(params)
    audit(conn, "export.all", "Exported all registers #{from} to #{to}")

    send_file_download(
      conn,
      Registers.zip(from, to),
      "realinvoice-#{from}-to-#{to}.zip",
      "application/zip"
    )
  end

  def backup(conn, _params) do
    audit(conn, "export.backup", "Downloaded a full data backup")
    {zip, filename} = Backup.build()
    send_file_download(conn, zip, filename, "application/zip")
  end

  defp send_file_download(conn, binary, filename, content_type) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> send_download({:binary, binary}, filename: filename, content_type: content_type)
  end

  defp period(params) do
    today = Date.utc_today()
    from = parse(params["from"]) || FinancialYear.start_of(today)
    to = parse(params["to"]) || today
    if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}
  end

  defp parse(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse(_), do: nil

  defp audit(conn, action, summary),
    do: Audit.record(conn.assigns.current_scope, action, nil, summary: summary)
end
