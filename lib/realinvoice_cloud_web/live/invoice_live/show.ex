defmodule RealinvoiceCloudWeb.InvoiceLive.Show do
  @moduledoc """
  One invoice: who it was for, what was on it, and what it came to.

  The charged figures of a desk-issued invoice remain the desk's authority.
  Header corrections are available from the list's edit action.

  Any credit notes raised against it are shown underneath, with the net the
  invoice is actually worth once they are taken off.
  """
  use RealinvoiceCloudWeb, :live_view

  alias RealinvoiceCloud.Billing
  alias RealinvoiceCloudWeb.InvoiceDocument

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # A credit note against this invoice changes what it is worth, so the page
    # keeps itself current rather than showing a stale net.
    if connected?(socket), do: Billing.subscribe()

    {:ok, load_invoice(socket, id)}
  end

  @impl true
  def handle_info({:credit_note_created, note}, socket) do
    if note.original_invoice_id == socket.assigns.invoice.id do
      {:noreply, load_invoice(socket, socket.assigns.invoice.id)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:invoice_created, _invoice}, socket), do: {:noreply, socket}

  def handle_info({:invoice_updated, invoice}, socket) do
    if invoice.id == socket.assigns.invoice.id,
      do: {:noreply, load_invoice(socket, invoice.id)},
      else: {:noreply, socket}
  end

  def handle_info({:invoice_deleted, invoice}, socket) do
    if invoice.id == socket.assigns.invoice.id do
      {:noreply,
       socket |> put_flash(:info, "Invoice deleted.") |> push_navigate(to: ~p"/invoices")}
    else
      {:noreply, socket}
    end
  end

  defp load_invoice(socket, id) do
    invoice = Billing.get_invoice!(id)

    socket
    |> assign(:invoice, invoice)
    |> assign(:credited?, Billing.credited?(invoice))
    |> assign(:page_title, invoice.invoice_no)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:invoices}
      title={@invoice.invoice_no}
      subtitle={"#{date(@invoice.date)} · #{@invoice.store_node_id}"}
    >
      <:actions>
        <.link navigate={~p"/invoices"}>
          <.button variant="ghost" size="sm">
            <.icon name="hero-arrow-left" class="mr-1.5 size-4" /> All invoices
          </.button>
        </.link>
      </:actions>

      <div class="max-w-4xl space-y-8">
        <div class="flex flex-wrap items-center justify-between gap-3">
          <p class="text-sm text-muted-foreground">Invoice document</p>
          <div class="flex flex-wrap items-center gap-2">
            <form action={~p"/invoices/#{@invoice}/print"} method="get" target="_blank">
              <.button id="preview-invoice" type="submit" variant="outline" size="sm">
                <.icon name="hero-printer" class="mr-1.5 size-4" /> Print / preview
              </.button>
            </form>
            <form action={~p"/invoices/#{@invoice}/download"} method="get">
              <.button id="download-invoice-pdf" type="submit" size="sm">
                <.icon name="hero-arrow-down-tray" class="mr-1.5 size-4" /> Download PDF
              </.button>
            </form>
          </div>
        </div>
        <InvoiceDocument.document invoice={@invoice} />

        <section :if={@credited?}>
          <.section_heading
            title="Credit notes"
            description="Raised at the billing desk against this invoice. Each one reduces what the invoice is worth."
          />
          <div class="space-y-8">
            <div :for={note <- @invoice.credit_notes}>
              <.detail_list>
                <:row label="Credit note">{note.credit_note_no}</:row>

                <:row label="Date">{date(note.date)}</:row>

                <:row label="Reason">{note.reason || "—"}</:row>

                <:row label="Billing desk">
                  <.badge variant="secondary">{note.store_node_id}</.badge>
                </:row>

                <:row label="Raised by">{note.created_by || "—"}</:row>

                <:row label="Amount">−{money(note.grand_total)}</:row>
              </.detail_list>

              <div class="mt-4 overflow-x-auto">
                <.table>
                  <.table_header>
                    <.table_row>
                      <.table_head class="font-normal text-tertiary-foreground">Item</.table_head>

                      <.table_head class="text-right font-normal text-tertiary-foreground">
                        Qty
                      </.table_head>

                      <.table_head class="text-right font-normal text-tertiary-foreground">
                        Rate
                      </.table_head>

                      <.table_head class="text-right font-normal text-tertiary-foreground">
                        Tax
                      </.table_head>

                      <.table_head class="text-right font-normal text-tertiary-foreground">
                        Line total
                      </.table_head>
                    </.table_row>
                  </.table_header>

                  <.table_body>
                    <.table_row :for={line <- note.lines}>
                      <.table_cell>
                        <span class="font-medium">
                          {line.item.description || line.item.item_code}
                        </span>

                        <span class="block text-xs text-muted-foreground">
                          {line.item.item_code}{if line.item.uom, do: " · #{line.item.uom}"}
                        </span>
                      </.table_cell>

                      <.table_cell class="text-right whitespace-nowrap">{qty(line.qty)}</.table_cell>

                      <.table_cell class="text-right whitespace-nowrap">
                        {money(line.rate)}
                      </.table_cell>

                      <.table_cell class="text-right whitespace-nowrap">
                        {percent(line.tax_rate)}
                      </.table_cell>

                      <.table_cell class="text-right font-medium whitespace-nowrap">
                        {money(line.line_total)}
                      </.table_cell>
                    </.table_row>
                  </.table_body>
                </.table>
              </div>
            </div>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
