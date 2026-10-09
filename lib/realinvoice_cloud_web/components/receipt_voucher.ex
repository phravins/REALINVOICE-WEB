defmodule RealinvoiceCloudWeb.ReceiptVoucher do
  @moduledoc """
  A printable receipt voucher: the acknowledgement handed to a customer for
  money received, with the invoices it settled. Same paper styling as the
  invoice document.
  """
  use RealinvoiceCloudWeb, :html

  alias RealinvoiceCloud.Company
  alias RealinvoiceCloudWeb.InvoiceDocument

  attr :receipt, :map, required: true
  attr :issuer, :map, required: true
  attr :stylesheet, :string, required: true

  def page(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="robots" content="noindex, nofollow" />
        <title>{@receipt.number} · Receipt</title>
        
        <style>
          <%= Phoenix.HTML.raw(@stylesheet) %>
        </style>
        
        <script defer src={~p"/assets/js/app.js"}>
        </script>
      </head>
      
      <body class="invoice-export">
        <div class="invoice-print-toolbar">
          <.link href={~p"/receipts"}>← Back to receipts</.link>
          <button type="button" data-invoice-print>Print receipt</button>
        </div>
        
        <main>
          <article id="receipt-voucher" class="invoice-document">
            <header class="invoice-document-header">
              <div>
                <p class="invoice-brand-name">{@issuer.name}</p>
                
                <p class="invoice-brand-caption">RECEIPT VOUCHER</p>
              </div>
              
              <div class="invoice-heading">
                <h2>{@receipt.number}</h2>
                
                <p>Dated {date(@receipt.date)}</p>
              </div>
            </header>
            
            <div class="invoice-parties">
              <section>
                <h3>Received by</h3>
                
                <p class="invoice-party-name">{@issuer.name}</p>
                
                <p :if={@issuer.address} class="invoice-preserve-lines">{@issuer.address}</p>
                
                <p :if={@issuer.gstin}>GSTIN: {@issuer.gstin}</p>
              </section>
              
              <section>
                <h3>Received from</h3>
                
                <p class="invoice-party-name">{@receipt.customer.name}</p>
                
                <p :if={@receipt.customer.gstin}>GSTIN: {@receipt.customer.gstin}</p>
              </section>
            </div>
            
            <dl class="invoice-metadata">
              <div>
                <dt>Amount received</dt><dd>{money(@receipt.amount)}</dd>
              </div>
              
              <div :if={Decimal.gt?(@receipt.tds_amount, 0)}>
                <dt>TDS deducted</dt><dd>{money(@receipt.tds_amount)}</dd>
              </div>
              
              <div>
                <dt>Mode</dt><dd>{@receipt.mode}</dd>
              </div>
              
              <div :if={@receipt.reference}>
                <dt>Reference</dt><dd>{@receipt.reference}</dd>
              </div>
            </dl>
            
            <p class="invoice-amount-words" style="margin-top: 16px">
              {amount_in_words(@receipt.amount)}
            </p>
            
            <section :if={@receipt.allocations != []} class="invoice-lines-section">
              <h3 class="invoice-section-label">Against invoices</h3>
              
              <table class="invoice-lines">
                <thead>
                  <tr>
                    <th>Invoice</th><th>Date</th><th class="invoice-number">Amount settled</th>
                  </tr>
                </thead>
                
                <tbody>
                  <tr :for={a <- @receipt.allocations}>
                    <td>{a.invoice.invoice_no}</td>
                    
                    <td>{date(a.invoice.date)}</td>
                    
                    <td class="invoice-number">{money(a.amount)}</td>
                  </tr>
                </tbody>
              </table>
            </section>
            
            <p :if={@receipt.status == "cancelled"} style="margin-top: 16px; font-weight: 600">
              CANCELLED: {@receipt.cancel_reason}
            </p>
            
            <div class="invoice-sign-off">
              <p class="invoice-declaration">
                Subject to realisation of the cheque or transfer where applicable.
              </p>
              
              <div class="invoice-signatory">
                <p>For {@issuer.name}</p>
                 <div class="invoice-signature-space" />
                <p>Authorised signatory</p>
              </div>
            </div>
          </article>
        </main>
      </body>
    </html>
    """
  end

  @doc "The voucher as a complete HTML page."
  def html(receipt) do
    %{receipt: receipt, issuer: Company.issuer(), stylesheet: InvoiceDocument.stylesheet()}
    |> page()
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
  end
end
