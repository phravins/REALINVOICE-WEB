defmodule RealinvoiceCloudWeb.InvoicePdfStub do
  @moduledoc false

  def generate(html) do
    send(self(), {:pdf_document, html})
    {:ok, "%PDF-1.7\ninvoice-export-test\n%%EOF"}
  end
end
