defmodule RealinvoiceCloudWeb.Documents.ReceiptVoucherController do
  @moduledoc "The printable voucher for a customer receipt."
  use RealinvoiceCloudWeb, :controller

  plug RealinvoiceCloudWeb.Plugs.RequirePermission, :view_sales

  alias RealinvoiceCloud.Sales.Receipts
  alias RealinvoiceCloudWeb.ReceiptVoucher

  def print(conn, %{"id" => id}) do
    receipt = Receipts.get_receipt!(id)

    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> html(ReceiptVoucher.html(receipt))
  end
end
