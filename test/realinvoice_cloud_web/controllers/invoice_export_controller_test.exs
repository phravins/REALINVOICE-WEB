defmodule RealinvoiceCloudWeb.InvoiceExportControllerTest do
  use RealinvoiceCloudWeb.ConnCase, async: false

  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Billing

  alias RealinvoiceCloudWeb.InvoicePdfStub, as: PdfStub
  alias RealinvoiceCloudWeb.FailedInvoicePdfStub, as: FailedPdfStub

  setup do
    previous = Application.get_env(:realinvoice_cloud, :invoice_pdf_renderer)
    Application.put_env(:realinvoice_cloud, :invoice_pdf_renderer, PdfStub)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:realinvoice_cloud, :invoice_pdf_renderer, previous),
        else: Application.delete_env(:realinvoice_cloud, :invoice_pdf_renderer)
    end)

    :ok
  end

  test "print and download require a staff session", %{conn: conn} do
    invoice = invoice_fixture()

    for action <- ["print", "download"] do
      response = get(conn, "/invoices/#{invoice.id}/#{action}")
      assert redirected_to(response) == "/users/log-in"
    end

    refute_receive {:pdf_document, _}
  end

  describe "signed in" do
    setup :register_and_log_in_user

    test "print is a standalone invoice with stored amounts and escaped customer text", %{
      conn: conn
    } do
      customer = customer_fixture(%{name: "<script>alert('customer')</script>"})

      invoice =
        invoice_fixture(%{
          customer_id: customer.id,
          invoice_no: "RI-EXPORT",
          subtotal: "123.45",
          cgst: "1.23",
          sgst: "4.56",
          grand_total: "987.65",
          reference_no: "PO-747",
          notes: "Keep <b>this</b> as text"
        })

      conn = get(conn, ~p"/invoices/#{invoice}/print")
      html = html_response(conn, 200)
      document = LazyHTML.from_document(html)

      assert LazyHTML.query(document, "#invoice-document") |> Enum.count() == 1
      assert LazyHTML.query(document, "#print-invoice") |> Enum.count() == 1
      assert html =~ "₹123.45"
      assert html =~ "₹1.23"
      assert html =~ "₹4.56"
      assert html =~ "₹987.65"
      assert html =~ "PO-747"
      assert html =~ "&lt;script&gt;"
      assert html =~ "Keep &lt;b&gt;this&lt;/b&gt; as text"
      assert html =~ "data:font/woff2;base64,"
      refute html =~ "main-sidebar"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert Decimal.equal?(Billing.get_invoice!(invoice.id).grand_total, Decimal.new("987.65"))
    end

    test "download sends a PDF attachment with a desk-specific filename", %{conn: conn} do
      invoice = invoice_fixture(%{invoice_no: "RI-2026-0001", store_node_id: "POS-02"})
      conn = get(conn, ~p"/invoices/#{invoice}/download")

      assert response(conn, 200) =~ "%PDF-1.7"
      assert get_resp_header(conn, "content-type") == ["application/pdf"]
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
      assert disposition =~ "RealInvoice-POS-02-RI-2026-0001.pdf"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert_receive {:pdf_document, html}
      assert html =~ "RealInvoice"
      assert html =~ "RI-2026-0001"
      refute html =~ "id=\"print-invoice\""
      refute html =~ "<script"
    end

    test "credits are separate from original figures and net into the final amount", %{conn: conn} do
      invoice = invoice_fixture(%{grand_total: "1000.00"})

      note =
        credit_note_fixture(%{
          original_invoice_id: invoice.id,
          grand_total: "250.00",
          reason: "Returned item"
        })

      html = conn |> get(~p"/invoices/#{invoice}/print") |> html_response(200)

      assert html =~ "Grand total"
      assert html =~ "₹1,000.00"
      assert html =~ "Net after credits"
      assert html =~ "₹750.00"
      assert html =~ "₹250.00"
      assert html =~ note.credit_note_no
      assert html =~ "Rupees Seven Hundred Fifty Only"
    end

    test "a renderer failure returns to the invoice with a recovery message", %{conn: conn} do
      Application.put_env(:realinvoice_cloud, :invoice_pdf_renderer, FailedPdfStub)
      invoice = invoice_fixture()
      conn = get(conn, ~p"/invoices/#{invoice}/download")

      assert redirected_to(conn) == ~p"/invoices/#{invoice}"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Print / preview"
    end

    test "unknown invoices cannot be printed or downloaded", %{conn: conn} do
      for action <- ["print", "download"] do
        assert_error_sent 404, fn -> get(conn, "/invoices/999999999/#{action}") end
      end
    end
  end
end
