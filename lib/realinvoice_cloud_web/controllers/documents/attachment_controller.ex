defmodule RealinvoiceCloudWeb.Documents.AttachmentController do
  @moduledoc """
  The only way a purchase-bill attachment leaves the server: signed-in staff
  whose role can see purchases, always as a download, never rendered inline.
  """
  use RealinvoiceCloudWeb, :controller

  plug RealinvoiceCloudWeb.Plugs.RequirePermission, :view_purchases

  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Documents.Attachments

  def show(conn, %{"id" => id}) do
    attachment = Attachments.get!(id)
    path = Attachments.file_path(attachment)

    if File.regular?(path) do
      Audit.record(
        conn.assigns.current_scope,
        "bill.attachment_download",
        {"purchase_bill", attachment.purchase_bill_id},
        summary: "Downloaded #{attachment.filename}"
      )

      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
      |> send_download({:file, path},
        filename: attachment.filename,
        content_type: attachment.content_type
      )
    else
      conn |> put_status(:not_found) |> text("That file is no longer stored.")
    end
  end
end
