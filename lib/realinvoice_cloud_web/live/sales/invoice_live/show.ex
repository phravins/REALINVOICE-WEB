defmodule RealinvoiceCloudWeb.Sales.InvoiceLive.Show do
  @moduledoc """
  One invoice: who it was for, what was on it, and what it came to.

  The charged figures of a desk-issued invoice remain the desk's authority.
  Header corrections are available from the list's edit action.

  Any credit notes raised against it are shown underneath, with the net the
  invoice is actually worth once they are taken off.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_sales}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloudWeb.InvoiceDocument

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    # A credit note against this invoice changes what it is worth, so the page
    # keeps itself current rather than showing a stale net.
    if connected?(socket), do: Sales.subscribe()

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

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("cancel", %{"reason" => reason}, socket) do
    case Sales.cancel_invoice(socket.assigns.current_scope, socket.assigns.invoice, reason) do
      {:ok, invoice} ->
        {:noreply,
         socket
         |> load_invoice(invoice.id)
         |> put_flash(:info, "#{invoice.invoice_no} cancelled.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  defp load_invoice(socket, id) do
    invoice = Sales.get_invoice!(id)

    socket
    |> assign(:invoice, invoice)
    |> assign(:credited?, Sales.credited?(invoice))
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
        <div
          :if={Sales.cancelled?(@invoice)}
          id="cancelled-banner"
          class="rounded-lg border border-destructive/30 bg-destructive/10 p-3 text-sm"
        >
          <p class="font-medium text-destructive">
            Cancelled {datetime(@invoice.cancelled_at)}
          </p>
          
          <p class="text-muted-foreground">
            {@invoice.cancel_reason}. The number stays used and the invoice counts towards no figure.
          </p>
        </div>
        
        <p
          :if={@invoice.posted_after_lock}
          class="rounded-lg border border-border bg-muted/40 p-3 text-xs text-muted-foreground"
        >
          This desk invoice arrived after its period was locked. Check it with your accountant.
        </p>
        
        <div class="flex flex-wrap items-center justify-between gap-3">
          <p class="text-sm text-muted-foreground">Invoice document</p>
          
          <div class="flex flex-wrap items-center gap-2">
            <.link
              :if={@invoice.status == "issued" and can?(@current_scope, :manage_sales)}
              navigate={~p"/invoices/#{@invoice}/edit"}
            >
              <.button id="edit-invoice" variant="outline" size="sm">
                <.icon name="hero-pencil-square" class="mr-1.5 size-4" /> Edit
              </.button>
            </.link>
            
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
        <section
          :if={
            @invoice.status == "issued" and !Sales.owned_by_desk?(@invoice) and !@credited? and
              can?(@current_scope, :cancel_invoice)
          }
          id="cancel-invoice"
          class="rounded-lg border border-border p-4"
        >
          <.section_heading
            title="Cancel this invoice"
            description="A tax invoice is never deleted. Cancelling keeps the number used, removes it from every figure, and reports it as cancelled in GSTR-1."
          />
          <form phx-submit="cancel" class="flex flex-wrap items-end gap-3">
            <div class="min-w-64 flex-1 space-y-1.5">
              <.label for="cancel-reason">Reason</.label>
              
              <.input
                id="cancel-reason"
                name="reason"
                type="text"
                value=""
                maxlength="255"
                required
                placeholder="Raised in error / duplicate of another invoice"
              />
            </div>
            
            <.button
              id="confirm-cancel"
              type="submit"
              variant="destructive"
              size="sm"
              data-confirm={"Cancel #{@invoice.invoice_no}? This cannot be undone."}
            >
              Cancel invoice
            </.button>
          </form>
        </section>
        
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
