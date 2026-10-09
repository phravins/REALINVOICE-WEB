defmodule RealinvoiceCloudWeb.Sales.InvoiceLive.Index do
  @moduledoc """
  The invoice list: everything synced up from the billing desks.

  Filters live in the query string, so a filtered view can be linked, bookmarked
  and reloaded. The rows are a LiveView stream and the view subscribes to
  `RealinvoiceCloud.Sales`, so an invoice created through
  `Sales.create_invoice/1` is prepended live — that is the path ingest will
  take, and it works today even though nothing calls it in production yet.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_sales}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Receipts

  @filter_keys ~w(from to node q credited)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Sales.subscribe()

    {:ok,
     socket
     |> assign(:page_title, "Invoices")
     |> assign(:nodes, Sales.list_store_nodes())
     |> assign(:cancelling, nil)
     |> assign(:receipted, MapSet.new())
     |> stream_configure(:invoices, dom_id: &"invoice-#{&1.id}")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = Map.take(params, @filter_keys)
    invoices = Sales.list_invoices(filters)

    {:noreply,
     socket
     |> assign(:filters, filters)
     |> assign(:filtered?, filters != %{} and Enum.any?(filters, fn {_k, v} -> v != "" end))
     |> assign(:count, length(invoices))
     |> assign(:total, sum_grand_total(invoices))
     |> assign(:credited_total, sum_credited(invoices))
     |> assign(:receipted, receipted_ids(invoices))
     |> stream(:invoices, invoices, reset: true)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    filters =
      params
      |> Map.take(@filter_keys)
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    {:noreply, push_patch(socket, to: ~p"/invoices?#{filters}", replace: true)}
  end

  def handle_event("clear_filters", _params, socket) do
    {:noreply, push_patch(socket, to: ~p"/invoices")}
  end

  # The row's trash icon. A tax invoice is never deleted, so it opens the
  # cancel dialog; Sales.cancel_invoice/3 re-checks every rule on submit.
  def handle_event("start_cancel", %{"id" => id}, socket) do
    {:noreply, assign(socket, :cancelling, Sales.get_invoice!(id))}
  end

  def handle_event("close_cancel", _params, socket) do
    {:noreply, assign(socket, :cancelling, nil)}
  end

  def handle_event("cancel", %{"reason" => reason}, socket) do
    case Sales.cancel_invoice(socket.assigns.current_scope, socket.assigns.cancelling, reason) do
      {:ok, invoice} ->
        {:noreply,
         socket
         |> assign(:cancelling, nil)
         |> reload_invoices()
         |> put_flash(:info, "#{invoice.invoice_no} cancelled.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  # Mirrors the guards in Sales.cancel_invoice/3, so the icon says why it is
  # unavailable instead of failing after the user has typed a reason.
  defp cancel_block_reason(invoice, scope, receipted) do
    cond do
      !can?(scope, :cancel_invoice) ->
        "Only the owner can cancel an invoice"

      Sales.cancelled?(invoice) ->
        "Already cancelled"

      Sales.credited?(invoice) ->
        "Has credit notes, so it cannot be cancelled"

      MapSet.member?(receipted, invoice.id) ->
        "Receipts are recorded against it; cancel those first"

      true ->
        nil
    end
  end

  defp reload_invoices(socket) do
    invoices = Sales.list_invoices(socket.assigns.filters)

    socket
    |> assign(:count, length(invoices))
    |> assign(:total, sum_grand_total(invoices))
    |> assign(:credited_total, sum_credited(invoices))
    |> assign(:receipted, receipted_ids(invoices))
    |> stream(:invoices, invoices, reset: true)
  end

  # Invoices that receipts have settled, looked up once per load rather than
  # once per row; Sales.cancel_invoice/3 refuses to cancel those.
  defp receipted_ids(invoices) do
    invoices
    |> Enum.map(& &1.id)
    |> Receipts.received_by_invoice()
    |> Map.keys()
    |> MapSet.new()
  end

  # A credit note changes an existing row's credit column and the net total, so
  # the affected invoice is re-read and swapped in place.
  @impl true
  def handle_info({event, _invoice}, socket) when event in [:invoice_updated, :invoice_deleted] do
    {:noreply, reload_invoices(socket)}
  end

  def handle_info({:credit_note_created, note}, socket) do
    invoice = Sales.get_invoice!(note.original_invoice_id)

    if Sales.matches_filters?(invoice, socket.assigns.filters) do
      {:noreply,
       socket
       |> stream_insert(:invoices, invoice)
       |> assign(:credited_total, Decimal.add(socket.assigns.credited_total, note.grand_total))}
    else
      # It no longer belongs in this view (an "uncredited" filter, say), so drop
      # it rather than leave a row that contradicts the filter.
      {:noreply,
       socket
       |> stream_delete(:invoices, invoice)
       |> assign(:count, max(socket.assigns.count - 1, 0))
       |> assign(:total, Decimal.sub(socket.assigns.total, invoice.grand_total))}
    end
  end

  def handle_info({:invoice_created, invoice}, socket) do
    # Only surface it if it belongs in the view the user is actually looking at,
    # otherwise a filtered list would start showing rows that contradict its
    # own filters.
    if Sales.matches_filters?(invoice, socket.assigns.filters) do
      {:noreply,
       socket
       |> stream_insert(:invoices, invoice, at: 0)
       |> assign(:count, socket.assigns.count + 1)
       |> assign(:total, Decimal.add(socket.assigns.total, invoice.grand_total))
       |> assign(:nodes, Sales.list_store_nodes())}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp sum_grand_total(invoices) do
    invoices
    |> Enum.reject(&Sales.cancelled?/1)
    |> Enum.reduce(Decimal.new("0.00"), &Decimal.add(&2, &1.grand_total))
  end

  defp sum_credited(invoices) do
    Enum.reduce(invoices, Decimal.new("0.00"), fn invoice, acc ->
      Decimal.add(acc, Sales.credited_total(invoice))
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:invoices}
      title="Invoices"
      subtitle="Everything your billing desks have sent up"
    >
      <:actions>
        <.link navigate={~p"/invoices/new"}>
          <.button size="sm">
            <.icon name="hero-plus" class="mr-1.5 size-4" /> New invoice
          </.button>
        </.link>
      </:actions>

      <div class="space-y-3">
        <.filter_bar filters={@filters} nodes={@nodes} filtered?={@filtered?} />
        <div class="flex items-baseline justify-between gap-4 text-sm">
          <p class="text-muted-foreground">
            {@count} {if @count == 1, do: "invoice", else: "invoices"}
          </p>

          <p class="text-muted-foreground">
            <span :if={Decimal.gt?(@credited_total, 0)}>
              Billed {money(@total)} less {money(@credited_total)} credited ·
            </span>
            Net
            <span class="font-medium text-foreground">
              {money(Decimal.sub(@total, @credited_total))}
            </span>
          </p>
        </div>

        <div class="relative overflow-x-auto">
          <.table>
            <.table_header>
              <.table_row>
                <.sno_head />
                <.table_head class="font-normal text-tertiary-foreground">Invoice No</.table_head>

                <.table_head class="font-normal text-tertiary-foreground">Date</.table_head>

                <.table_head class="font-normal text-tertiary-foreground">Customer</.table_head>

                <.table_head class="font-normal text-tertiary-foreground">Node</.table_head>

                <.table_head class="font-normal text-tertiary-foreground">Payment</.table_head>

                <.table_head class="text-right font-normal text-tertiary-foreground">
                  Credits
                </.table_head>

                <.table_head class="text-right font-normal text-tertiary-foreground">
                  Grand Total
                </.table_head>

                <.table_head class="w-28 text-right font-normal text-tertiary-foreground">
                  Actions
                </.table_head>
              </.table_row>
            </.table_header>

            <.table_body phx-update="stream" id="invoices">
              <.table_row
                :for={{dom_id, invoice} <- @streams.invoices}
                id={dom_id}
              >
                <.sno_cell />
                <.table_cell class="font-medium">
                  <.link
                    navigate={~p"/invoices/#{invoice}"}
                    class={["hover:underline", invoice.status == "cancelled" && "line-through"]}
                  >
                    {invoice.invoice_no}
                  </.link>

                  <span
                    :if={invoice.status == "cancelled"}
                    class="ml-1.5 rounded bg-destructive/10 px-1.5 text-2xs font-medium text-destructive"
                  >
                    Cancelled
                  </span>
                </.table_cell>

                <.table_cell class="whitespace-nowrap">{date(invoice.date)}</.table_cell>

                <.table_cell>
                  <span :if={invoice.customer}>{invoice.customer.name}</span>
                  <span :if={is_nil(invoice.customer)} class="text-muted-foreground">
                    Counter sale
                  </span>
                </.table_cell>

                <.table_cell>
                  <.badge variant="secondary">{invoice.store_node_id}</.badge>
                </.table_cell>

                <.table_cell>{invoice.payment_type}</.table_cell>

                <.table_cell class="text-right whitespace-nowrap">
                  <span :if={Sales.credited?(invoice)} class="text-muted-foreground">
                    −{money(Sales.credited_total(invoice))}
                    <span class="ml-1 text-xs">
                      ({invoice.credit_note_count})
                    </span>
                  </span>
                  <span :if={!Sales.credited?(invoice)} class="text-muted-foreground">—</span>
                </.table_cell>

                <.table_cell class="text-right font-medium whitespace-nowrap">
                  <span :if={!Sales.credited?(invoice)}>{money(invoice.grand_total)}</span>
                  <span :if={Sales.credited?(invoice)}>
                    {money(Sales.net_total(invoice))}
                    <span class="block text-xs font-normal text-muted-foreground line-through">
                      {money(invoice.grand_total)}
                    </span>
                  </span>
                </.table_cell>

                <.table_cell>
                  <.row_actions
                    edit_path={~p"/invoices/#{invoice}/edit"}
                    download_path={~p"/invoices/#{invoice}/download"}
                    record_id={invoice.id}
                    label={"invoice #{invoice.invoice_no}"}
                    editable={invoice.status == "issued" and can?(@current_scope, :manage_sales)}
                    delete_event="start_cancel"
                    delete_verb="Cancel"
                    delete_disabled_reason={cancel_block_reason(invoice, @current_scope, @receipted)}
                  />
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>

        <.empty_state
          :if={@count == 0}
          icon="hero-document-text"
          title={if @filtered?, do: "No matching invoices", else: "No invoices yet"}
          message={
            if @filtered?,
              do: "No invoice matches these filters.",
              else: "Invoices will appear here once your billing desks start syncing."
          }
        />
      </div>
      <.cancel_dialog :if={@cancelling} invoice={@cancelling} />
    </Layouts.app>
    """
  end

  attr :invoice, :map, required: true

  defp cancel_dialog(assigns) do
    ~H"""
    <div
      id="cancel-invoice-dialog"
      class="fixed inset-0 z-50 flex items-center justify-center bg-foreground/30 p-4 motion-safe:animate-[fade-in_120ms_ease-out]"
      role="dialog"
      aria-modal="true"
      aria-labelledby="cancel-invoice-title"
      phx-window-keydown="close_cancel"
      phx-key="escape"
    >
      <div
        class="w-full max-w-md rounded-lg border border-border bg-background p-5 shadow-xl"
        phx-click-away="close_cancel"
      >
        <h2 id="cancel-invoice-title" class="text-sm font-semibold">
          Cancel invoice {@invoice.invoice_no}?
        </h2>

        <p class="mt-1 text-sm text-muted-foreground">
          A tax invoice is never deleted. Cancelling keeps the number used, removes it from
          every figure, and reports it as cancelled in GSTR-1. This cannot be undone.
        </p>
        <p
          :if={Sales.owned_by_desk?(@invoice)}
          id="cancel-invoice-desk-note"
          class="mt-2 rounded-md bg-muted/50 px-3 py-2 text-xs text-muted-foreground"
        >
          This invoice was raised at billing desk <span class="font-medium text-foreground">{@invoice.store_node_id}</span>. The desk is
          told about the cancellation on its next sync.
        </p>

        <form id="cancel-invoice-form" phx-submit="cancel" class="mt-4 space-y-4">
          <div class="space-y-1.5">
            <.label for="cancel-reason">Reason</.label>

            <.input
              id="cancel-reason"
              name="reason"
              type="text"
              value=""
              maxlength="255"
              required
              autocomplete="off"
              placeholder="Raised in error / duplicate of another invoice"
              phx-mounted={JS.focus()}
            />
          </div>

          <div class="flex justify-end gap-2">
            <.button type="button" variant="ghost" size="sm" phx-click="close_cancel">
              Keep invoice
            </.button>

            <.button
              id="confirm-cancel"
              type="submit"
              variant="destructive"
              size="sm"
              phx-disable-with="Cancelling…"
            >
              Cancel invoice
            </.button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  attr :filters, :map, required: true
  attr :nodes, :list, required: true
  attr :filtered?, :boolean, required: true

  defp filter_bar(assigns) do
    ~H"""
    <form
      id="invoice-filters"
      phx-change="filter"
      phx-submit="filter"
      class="flex flex-wrap items-end gap-3"
    >
      <div class="min-w-56 flex-1 space-y-1.5">
        <.label for="filter-q">Search</.label>

        <.input
          id="filter-q"
          type="text"
          name="q"
          value={@filters["q"]}
          placeholder="Invoice number or customer"
          phx-debounce="300"
        />
      </div>

      <div class="space-y-1.5">
        <.label for="filter-from">From</.label>
        <.input id="filter-from" type="date" name="from" value={@filters["from"]} />
      </div>

      <div class="space-y-1.5">
        <.label for="filter-to">To</.label>
        <.input id="filter-to" type="date" name="to" value={@filters["to"]} />
      </div>

      <div class="space-y-1.5">
        <.label for="filter-node">Node</.label>

        <.select_input id="filter-node" name="node" value={@filters["node"]} prompt="All nodes">
          <option :for={node <- @nodes} value={node} selected={@filters["node"] == node}>
            {node}
          </option>
        </.select_input>
      </div>

      <div class="space-y-1.5">
        <.label for="filter-credited">Credits</.label>

        <.select_input
          id="filter-credited"
          name="credited"
          value={@filters["credited"]}
          prompt="Any"
        >
          <option value="credited" selected={@filters["credited"] == "credited"}>
            Corrected
          </option>

          <option value="uncredited" selected={@filters["credited"] == "uncredited"}>
            Not corrected
          </option>
        </.select_input>
      </div>

      <.button :if={@filtered?} type="button" variant="ghost" phx-click="clear_filters">
        Clear
      </.button>
    </form>
    """
  end
end
