defmodule RealinvoiceCloud.InvoicePdfTest do
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Documents.InvoicePdf

  test "filenames distinguish desks and remove path separators and header characters" do
    assert InvoicePdf.filename(%{store_node_id: "POS-01", invoice_no: "RI-2026-0001"}) ==
             "RealInvoice-POS-01-RI-2026-0001.pdf"

    refute InvoicePdf.filename(%{store_node_id: "POS-02", invoice_no: "RI-2026-0001"}) ==
             InvoicePdf.filename(%{store_node_id: "POS-01", invoice_no: "RI-2026-0001"})

    filename = InvoicePdf.filename(%{store_node_id: "../desk", invoice_no: "invoice/\"\r\nname"})
    refute filename =~ "/"
    refute filename =~ "\""
    refute filename =~ "\r"
    refute filename =~ "\n"
  end

  test "a missing browser returns an error instead of a fake PDF" do
    assert {:error, :render_failed} =
             InvoicePdf.generate("<html><body>Invoice</body></html>",
               browser: Path.join(System.tmp_dir!(), "realinvoice-no-such-browser")
             )
  end

  @tag skip: not InvoicePdf.available?()
  test "the installed browser generates an actual PDF" do
    assert {:ok, pdf} =
             InvoicePdf.generate(
               "<!doctype html><html><head><meta charset=\"utf-8\"></head><body><h1>RealInvoice</h1><p>₹12,34,567.50</p></body></html>"
             )

    assert <<"%PDF-", _::binary>> = pdf
    assert byte_size(pdf) > 1000
    assert pdf =~ "/Type /Page"
  end
end
