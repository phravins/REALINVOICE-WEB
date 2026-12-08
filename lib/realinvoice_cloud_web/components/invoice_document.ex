defmodule RealinvoiceCloudWeb.InvoiceDocument do
  @moduledoc """
  The shared RealInvoice document for the invoice page, printing and PDF export.

  Layout reference: Zoho's public Simple invoice template (see README).
  All invoice and tax figures are read from the stored document. Credits are
  shown separately, with the original invoice total retained for reference.
  """
  use RealinvoiceCloudWeb, :html

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Gst.Tax
  alias RealinvoiceCloud.Gst.Gstin
  alias RealinvoiceCloud.Gst.States

  # The document's tables and toolbar buttons call SaladUI's components by
  # name. The app's own `table`/`button` now draw the TransAcct kit's markup,
  # whose `.dt` cell rules would change the printed invoice; the document must
  # stay exactly as it prints, so it keeps SaladUI's markup.

  attr :invoice, :map, required: true

  attr :copy, :string,
    default: "original",
    values: ~w(original duplicate triplicate),
    doc: "which of the Rule 48 copies this print is"

  def document(assigns) do
    invoice = assigns.invoice
    place = place_of_supply(invoice)
    summary = Tax.hsn_summary(invoice.lines, place)
    stored_tax = invoice.cgst |> Decimal.add(invoice.sgst) |> Decimal.add(invoice.igst)

    assigns =
      assigns
      |> assign(:issuer, issuer())
      |> assign(:credited?, Sales.credited?(invoice))
      |> assign(:net_total, Sales.net_total(invoice))
      |> assign(:discounted?, Enum.any?(invoice.lines, &positive?(&1.discount)))
      |> assign(:discount_total, discount_total(invoice.lines))
      |> assign(:title, document_title(invoice))
      |> assign(:place, place)
      |> assign(:hsn, summary)
      # The per-HSN tax is derived from the lines. Shown only when it adds up to
      # the tax actually charged; otherwise only the taxable values are, and
      # the document never states a figure the invoice did not charge.
      |> assign(:hsn_tax?, Decimal.eq?(summary.tax_total, stored_tax))
      |> assign(:inter_state?, positive?(invoice.igst))

    ~H"""
    <article
      id="invoice-document"
      class="invoice-document"
      aria-label={"#{@title} #{@invoice.invoice_no}"}
    >
      <p class="invoice-copy-label">{copy_label(@copy)}</p>

      <header class="invoice-document-header">
        <div class="invoice-brand">
          <div class="invoice-brand-mark" aria-hidden="true">
            <.icon name="hero-receipt-percent" />
          </div>

          <div>
            <p class="invoice-brand-name">{@issuer[:name] || "RealInvoice"}</p>

            <p id="invoice-title" class="invoice-brand-caption">{String.upcase(@title)}</p>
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
          <h3>Supplier</h3>

          <p class="invoice-party-name">{@issuer[:name] || "RealInvoice"}</p>

          <p :if={@issuer[:address]} class="invoice-preserve-lines">{@issuer[:address]}</p>

          <p :if={@issuer[:gstin]}>GSTIN: <strong>{@issuer[:gstin]}</strong></p>

          <p :if={@issuer[:pan] || Gstin.pan(@issuer[:gstin])}>
            PAN: {@issuer[:pan] || Gstin.pan(@issuer[:gstin])}
          </p>

          <p>State: {state_with_code(issuer_state(@issuer))}</p>

          <p :if={@issuer[:email]}>{@issuer[:email]}</p>

          <p :if={@issuer[:phone]}>{@issuer[:phone]}</p>

          <p>Billing desk · {@invoice.store_node_id}</p>
        </section>

        <section>
          <h3>Bill to</h3>

          <%= if @invoice.customer do %>
            <p class="invoice-party-name">{@invoice.customer.name}</p>

            <p :if={@invoice.customer.address} class="invoice-preserve-lines">
              {@invoice.customer.address}
            </p>

            <p :if={@invoice.customer.gstin}>GSTIN: <strong>{@invoice.customer.gstin}</strong></p>

            <p :if={!@invoice.customer.gstin}>Unregistered</p>

            <p :if={@invoice.customer.gstin && Gstin.state(@invoice.customer.gstin)}>
              State: {state_with_code(elem(Gstin.state(@invoice.customer.gstin), 1))}
            </p>

            <p :if={@invoice.customer.mobile}>{@invoice.customer.mobile}</p>
          <% else %>
            <p class="invoice-party-name">Counter sale</p>

            <p>
              A counter sale to an unregistered buyer — no customer was recorded against this invoice.
            </p>
          <% end %>
        </section>
      </div>

      <dl class="invoice-metadata">
        <div>
          <dt>Invoice date</dt><dd>{date(@invoice.date)}</dd>
        </div>

        <div>
          <dt>Place of supply</dt><dd id="invoice-place-of-supply">{state_with_code(@place)}</dd>
        </div>

        <div>
          <dt>Reverse charge</dt><dd>{if @invoice.reverse_charge, do: "Yes", else: "No"}</dd>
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
          <SaladUI.Table.table class="invoice-lines">
            <SaladUI.Table.table_header>
              <SaladUI.Table.table_row>
                <SaladUI.Table.table_head class="invoice-row-number">#</SaladUI.Table.table_head>

                <SaladUI.Table.table_head>Item &amp; description</SaladUI.Table.table_head>

                <SaladUI.Table.table_head>HSN/SAC</SaladUI.Table.table_head>

                <SaladUI.Table.table_head class="invoice-number">Qty</SaladUI.Table.table_head>

                <SaladUI.Table.table_head class="invoice-number">Rate</SaladUI.Table.table_head>

                <SaladUI.Table.table_head :if={@discounted?} class="invoice-number">
                  Disc.
                </SaladUI.Table.table_head>

                <SaladUI.Table.table_head class="invoice-number">GST</SaladUI.Table.table_head>

                <SaladUI.Table.table_head class="invoice-number">
                  Taxable value
                </SaladUI.Table.table_head>
              </SaladUI.Table.table_row>
            </SaladUI.Table.table_header>

            <SaladUI.Table.table_body>
              <SaladUI.Table.table_row :for={{line, index} <- Enum.with_index(@invoice.lines, 1)}>
                <SaladUI.Table.table_cell class="invoice-row-number">
                  {index}
                </SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell class="invoice-item">
                  <span class="invoice-item-name">{line.item.description || line.item.item_code}</span>
                  <span class="invoice-item-code">{line.item.item_code}{if line.item.uom,
                    do: " · #{line.item.uom}"}</span>
                </SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell class="invoice-nowrap">
                  {Tax.line_hsn(line) || "—"}
                </SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell class="invoice-number">
                  {qty(line.qty)}<span :if={line.item.uom} class="invoice-unit">{line.item.uom}</span>
                </SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell class="invoice-number">
                  {money(line.rate)}
                </SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell :if={@discounted?} class="invoice-number">
                  {if positive?(line.discount), do: percent(line.discount), else: "—"}
                </SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell class="invoice-number">
                  {percent(line.tax_rate)}
                </SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell class="invoice-number invoice-line-total">
                  {money(line.line_total)}
                </SaladUI.Table.table_cell>
              </SaladUI.Table.table_row>
            </SaladUI.Table.table_body>
          </SaladUI.Table.table>
        </div>
      </section>

      <section :if={@hsn.rows != []} id="hsn-summary" class="invoice-lines-section">
        <h3 class="invoice-section-label">HSN/SAC-wise tax summary</h3>

        <div class="invoice-table-scroll">
          <SaladUI.Table.table class="invoice-lines">
            <SaladUI.Table.table_header>
              <SaladUI.Table.table_row>
                <SaladUI.Table.table_head>HSN/SAC</SaladUI.Table.table_head>

                <SaladUI.Table.table_head class="invoice-number">
                  Taxable value
                </SaladUI.Table.table_head>

                <%= if @inter_state? do %>
                  <SaladUI.Table.table_head class="invoice-number">
                    IGST rate
                  </SaladUI.Table.table_head>

                  <SaladUI.Table.table_head :if={@hsn_tax?} class="invoice-number">
                    IGST
                  </SaladUI.Table.table_head>
                <% else %>
                  <SaladUI.Table.table_head class="invoice-number">
                    CGST rate
                  </SaladUI.Table.table_head>

                  <SaladUI.Table.table_head :if={@hsn_tax?} class="invoice-number">
                    CGST
                  </SaladUI.Table.table_head>

                  <SaladUI.Table.table_head class="invoice-number">
                    SGST/UTGST rate
                  </SaladUI.Table.table_head>

                  <SaladUI.Table.table_head :if={@hsn_tax?} class="invoice-number">
                    SGST/UTGST
                  </SaladUI.Table.table_head>
                <% end %>

                <SaladUI.Table.table_head :if={@hsn_tax?} class="invoice-number">
                  Total tax
                </SaladUI.Table.table_head>
              </SaladUI.Table.table_row>
            </SaladUI.Table.table_header>

            <SaladUI.Table.table_body>
              <SaladUI.Table.table_row :for={row <- @hsn.rows}>
                <SaladUI.Table.table_cell>{row.hsn_sac || "—"}</SaladUI.Table.table_cell>

                <SaladUI.Table.table_cell class="invoice-number">
                  {money(row.taxable)}
                </SaladUI.Table.table_cell>

                <%= if @inter_state? do %>
                  <SaladUI.Table.table_cell class="invoice-number">
                    {percent(row.tax_rate)}
                  </SaladUI.Table.table_cell>

                  <SaladUI.Table.table_cell :if={@hsn_tax?} class="invoice-number">
                    {money(row.igst)}
                  </SaladUI.Table.table_cell>
                <% else %>
                  <SaladUI.Table.table_cell class="invoice-number">
                    {percent(half(row.tax_rate))}
                  </SaladUI.Table.table_cell>

                  <SaladUI.Table.table_cell :if={@hsn_tax?} class="invoice-number">
                    {money(row.cgst)}
                  </SaladUI.Table.table_cell>

                  <SaladUI.Table.table_cell class="invoice-number">
                    {percent(half(row.tax_rate))}
                  </SaladUI.Table.table_cell>

                  <SaladUI.Table.table_cell :if={@hsn_tax?} class="invoice-number">
                    {money(row.sgst)}
                  </SaladUI.Table.table_cell>
                <% end %>

                <SaladUI.Table.table_cell :if={@hsn_tax?} class="invoice-number">
                  {money(row.tax)}
                </SaladUI.Table.table_cell>
              </SaladUI.Table.table_row>
            </SaladUI.Table.table_body>
          </SaladUI.Table.table>
        </div>
      </section>

      <div class="invoice-bottom">
        <section class="invoice-notes">
          <h3>Notes</h3>

          <p :if={@invoice.notes} class="invoice-preserve-lines">{@invoice.notes}</p>

          <p :if={@issuer[:terms]} class="invoice-preserve-lines">{@issuer[:terms]}</p>

          <p :if={@issuer[:bank_account]} id="invoice-bank">
            Bank: {@issuer[:bank_name]} · A/c {@issuer[:bank_account]} · IFSC {@issuer[:ifsc]}
          </p>

          <p :if={@issuer[:upi_id]}>UPI: {@issuer[:upi_id]}</p>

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

          <div :if={nonzero?(@invoice.round_off)} id="invoice-round-off">
            <dt>Round off</dt><dd>{signed(@invoice.round_off)}</dd>
          </div>

          <div class={if !@credited?, do: "invoice-final-total"}>
            <dt>{if @credited?, do: "Grand total", else: "Amount payable"}</dt><dd>
              {money(@invoice.grand_total)}
            </dd>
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

        <SaladUI.Table.table class="invoice-lines">
          <SaladUI.Table.table_header>
            <SaladUI.Table.table_row>
              <SaladUI.Table.table_head>Credit note</SaladUI.Table.table_head><SaladUI.Table.table_head>
                Date
              </SaladUI.Table.table_head><SaladUI.Table.table_head>
                Reason
              </SaladUI.Table.table_head><SaladUI.Table.table_head class="invoice-number">
                Amount
              </SaladUI.Table.table_head>
            </SaladUI.Table.table_row>
          </SaladUI.Table.table_header>

          <SaladUI.Table.table_body>
            <SaladUI.Table.table_row :for={note <- @invoice.credit_notes}>
              <SaladUI.Table.table_cell>{note.credit_note_no}</SaladUI.Table.table_cell>

              <SaladUI.Table.table_cell class="invoice-nowrap">
                {date(note.date)}
              </SaladUI.Table.table_cell>

              <SaladUI.Table.table_cell>{note.reason || "—"}</SaladUI.Table.table_cell>

              <SaladUI.Table.table_cell class="invoice-number">
                −{money(note.grand_total)}
              </SaladUI.Table.table_cell>
            </SaladUI.Table.table_row>
          </SaladUI.Table.table_body>
        </SaladUI.Table.table>
      </section>

      <div class="invoice-sign-off">
        <p class="invoice-declaration">
          Declaration: we declare that this invoice shows the actual price of the goods or services
          described and that all particulars are true and correct.
          <span :if={@invoice.reverse_charge}>
            Tax on this supply is payable by the recipient under reverse charge.
          </span>
        </p>

        <div id="invoice-signatory" class="invoice-signatory">
          <p>For {@issuer[:name] || "RealInvoice"}</p>
          <div class="invoice-signature-space" />
          <p>Authorised signatory</p>
        </div>
      </div>

      <footer class="invoice-document-footer">
        <span>Generated with RealInvoice · subject to the jurisdiction of the supplier's state</span>
        <span>{@invoice.store_node_id} · {@invoice.invoice_no}</span>
      </footer>
    </article>
    """
  end

  # Rule 46 calls it a tax invoice; a supply that carries no tax at all (every
  # line nil-rated or exempt) is a bill of supply under Rule 49 instead.
  defp document_title(invoice) do
    if Enum.any?(invoice.lines, &positive?(&1.tax_rate)) or
         positive?(invoice.cgst) or positive?(invoice.igst),
       do: "Tax invoice",
       else: "Bill of supply"
  end

  # Rule 48: the original goes to the recipient, the duplicate to the
  # transporter and the triplicate stays with the supplier.
  defp copy_label("duplicate"), do: "Duplicate for transporter"
  defp copy_label("triplicate"), do: "Triplicate for supplier"
  defp copy_label(_original), do: "Original for recipient"

  # The recorded place of supply, else the state in the buyer's GSTIN, else (a
  # counter sale) the state the supplier bills from.
  defp place_of_supply(%{customer: %{place_of_supply: place}})
       when is_binary(place) and place != "",
       do: place

  defp place_of_supply(%{customer: %{gstin: gstin}}) when is_binary(gstin),
    do: States.from_gstin(gstin) || Tax.home_state()

  defp place_of_supply(_invoice), do: Tax.home_state()

  defp issuer_state(issuer) do
    issuer[:state] || States.from_gstin(issuer[:gstin]) || Tax.home_state()
  end

  # "Karnataka (29)" — Rule 46 wants the state's name and code together.
  defp state_with_code(name) do
    case Enum.find(States.options(), fn {state, _code} -> state == name end) do
      {state, code} -> "#{state} (#{code})"
      nil -> name
    end
  end

  defp half(rate), do: Decimal.div(rate, 2)

  defp nonzero?(nil), do: false
  defp nonzero?(amount), do: not Decimal.eq?(amount, 0)

  defp signed(amount) do
    if Decimal.negative?(amount),
      do: "−" <> money(Decimal.abs(amount)),
      else: "+" <> money(amount)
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
          <nav class="invoice-copy-switch" aria-label="Copy">
            <.link
              :for={copy <- ~w(original duplicate triplicate)}
              href={~p"/invoices/#{@invoice}/print?#{[copy: copy]}"}
              aria-current={@copy == copy && "page"}
            >
              {String.capitalize(copy)}
            </.link>
          </nav>

          <div class="invoice-print-actions">
            <SaladUI.Button.button
              id="print-invoice"
              type="button"
              variant="outline"
              size="sm"
              data-invoice-print
            >Print invoice</SaladUI.Button.button>
            <form method="get" action={~p"/invoices/#{@invoice}/download"}>
              <SaladUI.Button.button id="download-invoice-pdf" type="submit" size="sm">Download PDF</SaladUI.Button.button>
            </form>
          </div>
        </div>

        <main><.document invoice={@invoice} copy={@copy} /></main>
      </body>
    </html>
    """
  end

  @doc "Renders a self-contained document, including local CSS and embedded fonts."
  def html(invoice, toolbar? \\ false, copy \\ "original") do
    copy = if copy in ~w(original duplicate triplicate), do: copy, else: "original"

    %{invoice: invoice, toolbar?: toolbar?, copy: copy, stylesheet: stylesheet()}
    |> page()
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
  end

  @doc false
  def stylesheet do
    css = File.read!(Application.app_dir(:realinvoice_cloud, "priv/static/assets/css/app.css"))

    Enum.reduce(["inter-latin", "inter-latin-ext"], css, fn name, css ->
      font =
        File.read!(Application.app_dir(:realinvoice_cloud, "priv/static/fonts/#{name}.woff2"))

      String.replace(css, "/fonts/#{name}.woff2", "data:font/woff2;base64,#{Base.encode64(font)}")
    end)
  end

  defp issuer, do: RealinvoiceCloud.Company.issuer()

  defp discount_total(lines) do
    Enum.reduce(lines, Decimal.new("0.00"), fn line, total ->
      gross = line.qty |> Decimal.mult(line.rate) |> Decimal.round(2)
      Decimal.add(total, Decimal.sub(gross, line.line_total))
    end)
  end

  defp positive?(nil), do: false
  defp positive?(amount), do: Decimal.gt?(amount, 0)
end
