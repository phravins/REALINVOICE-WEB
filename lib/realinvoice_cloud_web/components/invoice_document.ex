defmodule RealinvoiceCloudWeb.InvoiceDocument do
  @moduledoc """
  The shared RealInvoice document for the invoice page, printing and PDF export.

  Layout reference: Zoho's public Simple invoice template (see README).
  All invoice and tax figures are read from the stored document. Credits are
  shown separately, with the original invoice total retained for reference.
  """
  use RealinvoiceCloudWeb, :html

  alias RealinvoiceCloud.Billing

  attr :invoice, :map, required: true

  def document(assigns) do
    assigns =
      assigns
      |> assign(:issuer, issuer())
      |> assign(:credited?, Billing.credited?(assigns.invoice))
      |> assign(:net_total, Billing.net_total(assigns.invoice))
      |> assign(:discounted?, Enum.any?(assigns.invoice.lines, &positive?(&1.discount)))
      |> assign(:discount_total, discount_total(assigns.invoice.lines))

    ~H"""
    <article
      id="invoice-document"
      class="invoice-document"
      aria-label={"Invoice #{@invoice.invoice_no}"}
    >
      <header class="invoice-document-header">
        <div class="invoice-brand">
          <div class="invoice-brand-mark" aria-hidden="true">
            <.icon name="hero-receipt-percent" />
          </div>
          <div>
            <p class="invoice-brand-name">RealInvoice</p>
            <p class="invoice-brand-caption">INVOICE</p>
          </div>
        </div>
        <div class="invoice-heading">
          <h2>{@invoice.invoice_no}</h2>
          <p>Issued {date(@invoice.date)}</p>
          <span class="invoice-desk">{@invoice.store_node_id}</span>
        </div>
      </header>

      <div class="invoice-parties">
        <section>
          <h3>From</h3>
          <p class="invoice-party-name">{@issuer[:name] || "RealInvoice"}</p>
          <p>Billing desk · {@invoice.store_node_id}</p>
          <p :if={@issuer[:address]} class="invoice-preserve-lines">{@issuer[:address]}</p>
          <p :if={@issuer[:gstin]}>GSTIN: {@issuer[:gstin]}</p>
          <p :if={@issuer[:email]}>{@issuer[:email]}</p>
          <p :if={@issuer[:phone]}>{@issuer[:phone]}</p>
        </section>
        <section>
          <h3>Bill to</h3>
          <%= if @invoice.customer do %>
            <p class="invoice-party-name">{@invoice.customer.name}</p>
            <p :if={@invoice.customer.gstin}>GSTIN: {@invoice.customer.gstin}</p>
            <p :if={@invoice.customer.place_of_supply}>
              Place of supply: {@invoice.customer.place_of_supply}
            </p>
            <p :if={@invoice.customer.mobile}>{@invoice.customer.mobile}</p>
          <% else %>
            <p class="invoice-party-name">Counter sale</p>
            <p>A counter sale — the desk recorded no customer against this invoice.</p>
          <% end %>
        </section>
      </div>

      <dl class="invoice-metadata">
        <div>
          <dt>Invoice date</dt><dd>{date(@invoice.date)}</dd>
        </div>
        <div>
          <dt>Payment type</dt><dd>{@invoice.payment_type}</dd>
        </div>
        <div :if={@invoice.due_date}>
          <dt>Due date</dt><dd>{date(@invoice.due_date)}</dd>
        </div>
        <div :if={@invoice.reference_no}>
          <dt>Reference / PO</dt><dd>{@invoice.reference_no}</dd>
        </div>
        <div :if={@invoice.created_by}>
          <dt>Billed by</dt><dd>{@invoice.created_by}</dd>
        </div>
      </dl>

      <section class="invoice-lines-section">
        <h3 class="invoice-section-label">Line items</h3>
        <div class="invoice-table-scroll">
          <.table class="invoice-lines">
            <.table_header>
              <.table_row>
                <.table_head class="invoice-row-number">#</.table_head>
                <.table_head>Item &amp; description</.table_head>
                <.table_head class="invoice-number">Qty</.table_head>
                <.table_head class="invoice-number">Rate</.table_head>
                <.table_head :if={@discounted?} class="invoice-number">Disc.</.table_head>
                <.table_head class="invoice-number">GST</.table_head>
                <.table_head class="invoice-number">Taxable value</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row :for={{line, index} <- Enum.with_index(@invoice.lines, 1)}>
                <.table_cell class="invoice-row-number">{index}</.table_cell>
                <.table_cell class="invoice-item">
                  <span class="invoice-item-name">{line.item.description || line.item.item_code}</span>
                  <span class="invoice-item-code">{line.item.item_code}{if line.item.uom,
                    do: " · #{line.item.uom}"}</span>
                </.table_cell>
                <.table_cell class="invoice-number">{qty(line.qty)}</.table_cell>
                <.table_cell class="invoice-number">{money(line.rate)}</.table_cell>
                <.table_cell :if={@discounted?} class="invoice-number">
                  {if positive?(line.discount), do: percent(line.discount), else: "—"}
                </.table_cell>
                <.table_cell class="invoice-number">{percent(line.tax_rate)}</.table_cell>
                <.table_cell class="invoice-number invoice-line-total">
                  {money(line.line_total)}
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>
      </section>

      <div class="invoice-bottom">
        <section class="invoice-notes">
          <h3>Notes</h3>
          <p :if={@invoice.notes} class="invoice-preserve-lines">{@invoice.notes}</p>
          <p>Thank you for your business.</p>
          <p class="invoice-amount-caption">
            {if @credited?, do: "Net amount in words", else: "Amount in words"}
          </p>
          <p id="amount-in-words" class="invoice-amount-words">{amount_in_words(@net_total)}</p>
        </section>
        <dl class="invoice-totals" aria-label="Invoice totals">
          <div :if={@discounted?}>
            <dt>Discount given</dt><dd>−{money(@discount_total)}</dd>
          </div>
          <div>
            <dt>Taxable value</dt><dd>{money(@invoice.subtotal)}</dd>
          </div>
          <div :if={positive?(@invoice.cgst)}>
            <dt>CGST</dt><dd>{money(@invoice.cgst)}</dd>
          </div>
          <div :if={positive?(@invoice.sgst)}>
            <dt>SGST</dt><dd>{money(@invoice.sgst)}</dd>
          </div>
          <div :if={positive?(@invoice.igst)}>
            <dt>IGST</dt><dd>{money(@invoice.igst)}</dd>
          </div>
          <div class={if !@credited?, do: "invoice-final-total"}>
            <dt>Grand total</dt><dd>{money(@invoice.grand_total)}</dd>
          </div>
          <div :if={@credited?}>
            <dt>Credited</dt><dd>−{money(@invoice.credited_total)}</dd>
          </div>
          <div :if={@credited?} class="invoice-final-total">
            <dt>Net after credits</dt><dd>{money(@net_total)}</dd>
          </div>
          <div class="invoice-currency">
            <dt>Currency</dt><dd>INR · Indian rupees</dd>
          </div>
        </dl>
      </div>

      <section :if={@credited?} class="invoice-credit-ledger">
        <h3>Credit notes</h3>
        <p>
          Separate adjustments to this invoice. The original invoice and GST figures above remain as issued.
        </p>
        <.table class="invoice-lines">
          <.table_header>
            <.table_row>
              <.table_head>Credit note</.table_head><.table_head>Date</.table_head><.table_head>
                Reason
              </.table_head><.table_head class="invoice-number">Amount</.table_head>
            </.table_row>
          </.table_header>
          <.table_body>
            <.table_row :for={note <- @invoice.credit_notes}>
              <.table_cell>{note.credit_note_no}</.table_cell>
              <.table_cell class="invoice-nowrap">{date(note.date)}</.table_cell>
              <.table_cell>{note.reason || "—"}</.table_cell>
              <.table_cell class="invoice-number">−{money(note.grand_total)}</.table_cell>
            </.table_row>
          </.table_body>
        </.table>
      </section>

      <footer class="invoice-document-footer">
        <span>Generated with RealInvoice</span>
        <span>{@invoice.store_node_id} · {@invoice.invoice_no}</span>
      </footer>
    </article>
    """
  end

  def page(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta :if={@toolbar?} name="csrf-token" content={get_csrf_token()} />
        <meta name="robots" content="noindex, nofollow" />
        <meta
          http-equiv="Content-Security-Policy"
          content="default-src 'none'; style-src 'unsafe-inline'; font-src data:; script-src 'self'; connect-src 'self'; img-src data:; base-uri 'none'"
        />
        <title>{@invoice.invoice_no} · {@invoice.store_node_id} · RealInvoice</title>
        <style>
          <%= Phoenix.HTML.raw(@stylesheet) %>
        </style>
        <script :if={@toolbar?} defer src={~p"/assets/js/app.js"}>
        </script>
      </head>
      <body class="invoice-export">
        <div :if={@toolbar?} class="invoice-print-toolbar">
          <.link href={~p"/invoices/#{@invoice}"}>← Back to invoice</.link>
          <div class="invoice-print-actions">
            <.button id="print-invoice" type="button" variant="outline" size="sm" data-invoice-print>Print invoice</.button>
            <form method="get" action={~p"/invoices/#{@invoice}/download"}>
              <.button id="download-invoice-pdf" type="submit" size="sm">Download PDF</.button>
            </form>
          </div>
        </div>
        <main><.document invoice={@invoice} /></main>
      </body>
    </html>
    """
  end

  @doc "Renders a self-contained document, including local CSS and embedded fonts."
  def html(invoice, toolbar? \\ false) do
    %{invoice: invoice, toolbar?: toolbar?, stylesheet: stylesheet()}
    |> page()
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
  end

  defp stylesheet do
    css = File.read!(Application.app_dir(:realinvoice_cloud, "priv/static/assets/css/app.css"))

    Enum.reduce(["inter-latin", "inter-latin-ext"], css, fn name, css ->
      font =
        File.read!(Application.app_dir(:realinvoice_cloud, "priv/static/fonts/#{name}.woff2"))

      String.replace(css, "/fonts/#{name}.woff2", "data:font/woff2;base64,#{Base.encode64(font)}")
    end)
  end

  defp issuer, do: Application.get_env(:realinvoice_cloud, :invoice_issuer, [])

  defp discount_total(lines) do
    Enum.reduce(lines, Decimal.new("0.00"), fn line, total ->
      gross = line.qty |> Decimal.mult(line.rate) |> Decimal.round(2)
      Decimal.add(total, Decimal.sub(gross, line.line_total))
    end)
  end

  defp positive?(nil), do: false
  defp positive?(amount), do: Decimal.gt?(amount, 0)
end
