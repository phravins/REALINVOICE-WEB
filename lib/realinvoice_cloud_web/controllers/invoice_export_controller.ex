defmodule RealinvoiceCloudWeb.InvoiceExportController do
  use RealinvoiceCloudWeb, :controller

  alias RealinvoiceCloud.Billing
  alias RealinvoiceCloud.InvoicePdf
  alias RealinvoiceCloudWeb.InvoiceDocument

  def print(conn, %{"id" => id} = params) do
    invoice = Billing.get_invoice!(id)

    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> html(InvoiceDocument.html(invoice, true, params["copy"] || "original"))
  end

  def download(conn, %{"id" => id}) do
    invoice = Billing.get_invoice!(id)
    renderer = Application.get_env(:realinvoice_cloud, :invoice_pdf_renderer, InvoicePdf)

    case renderer.generate(InvoiceDocument.html(invoice)) do
      {:ok, pdf} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> send_download({:binary, pdf},
          filename: InvoicePdf.filename(invoice),
          content_type: "application/pdf"
        )

      {:error, _reason} ->
        conn
        |> put_flash(
          :error,
          "The PDF could not be generated. Use Print / preview to print or save a PDF, or try downloading again."
        )
        |> redirect(to: ~p"/invoices/#{invoice}")
    end
  end
end
