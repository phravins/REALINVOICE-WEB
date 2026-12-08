defmodule RealinvoiceCloudWeb.Sales.InvoiceLive.Index do
  @moduledoc """
  The invoice list: the office's own invoices and everything the billing desks
  have synced up.

  Filters live in the query string, so a filtered view can be linked, bookmarked
  and reloaded. The rows are a LiveView stream and the view subscribes to
  `RealinvoiceCloud.Sales`, so an invoice that desk ingest creates through
  `Sales.create_invoice/1` is prepended live.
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
     |> assign(:received, %{})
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
     |> assign(:received, received_by_invoice(invoices))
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
  defp cancel_block_reason(invoice, scope, received) do
    cond do
      !can?(scope, :cancel_invoice) ->
        "Only the owner can cancel an invoice"

      Sales.cancelled?(invoice) ->
        "Already cancelled"

      Sales.credited?(invoice) ->
        "Has credit notes, so it cannot be cancelled"

      Map.has_key?(received, invoice.id) ->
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
    |> assign(:received, received_by_invoice(invoices))
    |> stream(:invoices, invoices, reset: true)
  end

  # What receipts have settled on each invoice, looked up once per load rather
  # than once per row. It drives the status tag, and Sales.cancel_invoice/3
  # refuses to cancel an invoice with receipts.
  defp received_by_invoice(invoices) do
    invoices
    |> Enum.map(& &1.id)
    |> Receipts.received_by_invoice()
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
      count={@count}
      flush
    >
      <:actions>
        <.button navigate={~p"/invoices/new"} size="sm">
          <.icon name="hero-plus" /> New invoice
        </.button>
      </:actions>

      <.filter_bar filters={@filters} nodes={@nodes} filtered?={@filtered?} />

      <div class="viewbar justify-between text-ink-2">
        <span class="tnum">{@count} {if @count == 1, do: "invoice", else: "invoices"}</span>
        <span class="tnum">
          <span :if={Decimal.gt?(@credited_total, 0)}>
            Billed {money(@total)} less {money(@credited_total)} credited ·
          </span>
          Net
          <strong class="font-semibold text-ink">{money(Decimal.sub(@total, @credited_total))}</strong>
        </span>
      </div>

      <div class="dt-wrap">
        <table class="dt">
          <thead>
            <tr>
              <.sno_head />
              <th>
                <.th icon="hero-hashtag">Invoice No</.th>
              </th>
              <th>
                <.th icon="hero-calendar">Date</.th>
              </th>
              <th>
                <.th icon="hero-user">Customer</.th>
              </th>
              <th class="hidden md:table-cell">
                <.th icon="hero-computer-desktop">Node</.th>
              </th>
              <th class="hidden 2xl:table-cell">
                <.th icon="hero-credit-card">Payment</.th>
              </th>
              <th>
                <.th icon="hero-check-circle">Status</.th>
              </th>
              <th class="num">
                <.th icon="hero-receipt-refund">Credits</.th>
              </th>
              <th class="num">
                <.th icon="hero-currency-rupee">Grand Total</.th>
              </th>
              <th class="cell-actions"><span class="sr-only">Actions</span></th>
            </tr>
          </thead>

          <tbody phx-update="stream" id="invoices">
            <tr :for={{dom_id, invoice} <- @streams.invoices} id={dom_id}>
              <.sno_cell />
              <td class="whitespace-nowrap font-medium">
                <.link
                  navigate={~p"/invoices/#{invoice}"}
                  class={["hover:underline", invoice.status == "cancelled" && "line-through"]}
                >
                  {invoice.invoice_no}
                </.link>
              </td>
              <td class="whitespace-nowrap tnum text-ink-2">{date(invoice.date)}</td>
              <td class="max-w-64 truncate">
                <span :if={invoice.customer}>{invoice.customer.name}</span>
                <span :if={is_nil(invoice.customer)} class="text-ink-3">Counter sale</span>
              </td>
              <td class="hidden md:table-cell">
                <.badge variant="secondary">{invoice.store_node_id}</.badge>
              </td>
              <td class="hidden text-ink-2 2xl:table-cell">{invoice.payment_type}</td>
              <td>
                <.invoice_status
                  id={"invoice-status-#{invoice.id}"}
                  invoice={invoice}
                  received={@received[invoice.id]}
                />
              </td>
              <td class="num">
                <span :if={Sales.credited?(invoice)} class="neg">
                  −{money(Sales.credited_total(invoice))}
                  <span class="ml-1 text-xs text-ink-3">({invoice.credit_note_count})</span>
                </span>
                <span :if={!Sales.credited?(invoice)} class="text-ink-4">—</span>
              </td>
              <td class="num font-medium">
                <span :if={!Sales.credited?(invoice)}>{money(invoice.grand_total)}</span>
                <span :if={Sales.credited?(invoice)}>
                  {money(Sales.net_total(invoice))}
                  <span class="block text-xs font-normal text-ink-3 line-through">
                    {money(invoice.grand_total)}
                  </span>
                </span>
              </td>
              <td class="cell-actions">
                <.row_actions
                  edit_path={~p"/invoices/#{invoice}/edit"}
                  download_path={~p"/invoices/#{invoice}/download"}
                  record_id={invoice.id}
                  label={"invoice #{invoice.invoice_no}"}
                  editable={invoice.status == "issued" and can?(@current_scope, :manage_sales)}
                  delete_event="start_cancel"
                  delete_verb="Cancel"
                  delete_disabled_reason={cancel_block_reason(invoice, @current_scope, @received)}
                />
              </td>
            </tr>
          </tbody>
        </table>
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

      <.cancel_dialog :if={@cancelling} invoice={@cancelling} />
    </Layouts.app>
    """
  end

  attr :invoice, :map, required: true

  defp cancel_dialog(assigns) do
    ~H"""
    <.modal
      id="cancel-invoice-dialog"
      variant="dialog"
      title={"Cancel invoice #{@invoice.invoice_no}?"}
      icon="hero-no-symbol"
      on_close="close_cancel"
    >
      <p class="text-ink-2">
        A tax invoice is never deleted. Cancelling keeps the number used, removes it from
        every figure, and reports it as cancelled in GSTR-1. This cannot be undone.
      </p>
      <div
        :if={Sales.owned_by_desk?(@invoice)}
        id="cancel-invoice-desk-note"
        class="callout callout-info mt-3"
      >
        <.icon name="hero-computer-desktop" />
        <span>
          This invoice was raised at billing desk <span class="font-medium">{@invoice.store_node_id}</span>. The desk is
          told about the cancellation on its next sync.
        </span>
      </div>

      <form id="cancel-invoice-form" phx-submit="cancel" class="mt-4">
        <div class="field">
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

        <div class="form-actions">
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
    </.modal>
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
      class="viewbar-row"
    >
      <label class="search min-w-48 flex-1">
        <.icon name="hero-magnifying-glass" />
        <.input
          id="filter-q"
          type="text"
          name="q"
          value={@filters["q"]}
          placeholder="Invoice number or customer"
          aria-label="Search"
          class="input-sm"
          phx-debounce="300"
        />
      </label>

      <span class="flex items-center gap-1.5 text-ink-3">
        <.input
          id="filter-from"
          type="date"
          name="from"
          value={@filters["from"]}
          aria-label="From"
          class="input-sm w-36"
        /> to
        <.input
          id="filter-to"
          type="date"
          name="to"
          value={@filters["to"]}
          aria-label="To"
          class="input-sm w-36"
        />
      </span>

      <.select_input
        id="filter-node"
        name="node"
        value={@filters["node"]}
        prompt="All nodes"
        aria-label="Node"
        class="input-sm w-auto"
      >
        <option :for={node <- @nodes} value={node} selected={@filters["node"] == node}>
          {node}
        </option>
      </.select_input>

      <.select_input
        id="filter-credited"
        name="credited"
        value={@filters["credited"]}
        prompt="Any credits"
        aria-label="Credits"
        class="input-sm w-auto"
      >
        <option value="credited" selected={@filters["credited"] == "credited"}>
          Corrected
        </option>
        <option value="uncredited" selected={@filters["credited"] == "uncredited"}>
          Not corrected
        </option>
      </.select_input>

      <.button
        :if={@filtered?}
        id="clear-filters"
        type="button"
        variant="ghost"
        size="sm"
        phx-click="clear_filters"
      >
        <.icon name="hero-x-mark" /> Clear
      </.button>
    </form>
    """
  end
end
