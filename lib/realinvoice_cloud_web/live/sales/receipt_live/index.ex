defmodule RealinvoiceCloudWeb.Sales.ReceiptLive.Index do
  @moduledoc "Money received from customers, and the invoices each receipt settled."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_sales}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Receipts

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Sales.subscribe()
    {:ok, assign(socket, :page_title, "Receipts")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    q = params["q"] || ""
    {:noreply, socket |> assign(:q, q) |> load()}
  end

  defp load(socket) do
    receipts = Receipts.list_receipts(%{q: socket.assigns.q})
    active = Enum.filter(receipts, &(&1.status == "active"))

    socket
    |> assign(:receipts, receipts)
    |> assign(:total, Enum.reduce(active, Decimal.new("0.00"), &Decimal.add(&2, &1.amount)))
  end

  @impl true
  def handle_event("filter", %{"q" => q}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/receipts?#{[q: q]}", replace: true)}

  def handle_event("cancel", %{"record_id" => id, "reason" => reason}, socket) do
    receipt = Receipts.get_receipt!(id)

    case Receipts.cancel_receipt(socket.assigns.current_scope, receipt, reason) do
      {:ok, _} ->
        {:noreply, socket |> load() |> put_flash(:info, "Receipt #{receipt.number} cancelled.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  @impl true
  def handle_info(_message, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:receipts}
      title="Receipts"
      subtitle="Money received from customers"
    >
      <:actions>
        <.link :if={can?(@current_scope, :manage_receipts)} navigate={~p"/receipts/new"}>
          <.button size="sm"><.icon name="hero-plus" class="mr-1.5 size-4" /> Record receipt</.button>
        </.link>
      </:actions>

      <div class="space-y-5">
        <form id="receipt-filters" phx-change="filter" phx-submit="filter" class="max-w-md">
          <.input name="q" value={@q} placeholder="Customer or receipt number" phx-debounce="300" />
        </form>

        <p class="text-sm text-muted-foreground">
          {length(@receipts)} {if length(@receipts) == 1, do: "receipt", else: "receipts"} ·
          <span class="font-medium text-foreground">Money received {money(@total)}</span>
        </p>

        <.record_table
          :if={@receipts != []}
          id="receipts"
          rows={@receipts}
          row_id={&"receipt-#{&1.id}"}
        >
          <:col :let={r} label="Receipt">
            <span class={["font-medium", r.status == "cancelled" && "line-through"]}>{r.number}</span>
            <span :if={r.status == "cancelled"} class="ml-1 text-xs text-destructive">cancelled</span>
          </:col>
          <:col :let={r} label="Date" class="whitespace-nowrap">{date(r.date)}</:col>
          <:col :let={r} label="Customer">
            <.link navigate={~p"/customers/#{r.customer_id}"} class="hover:underline">{r.customer.name}</.link>
          </:col>
          <:col :let={r} label="Mode">{r.mode}{if r.reference, do: " · #{r.reference}"}</:col>
          <:col :let={r} label="Invoices settled">
            <span class="text-xs text-muted-foreground">{Enum.map_join(
              r.allocations,
              ", ",
              & &1.invoice.invoice_no
            )}</span>
          </:col>
          <:col :let={r} label="TDS" align="right">{money(r.tds_amount)}</:col>
          <:col :let={r} label="Received" align="right">{money(r.amount)}</:col>
          <:action :let={r}>
            <a
              href={~p"/receipts/#{r}/print"}
              target="_blank"
              class="mr-1 text-xs text-primary hover:underline"
            >Voucher</a>
            <form
              :if={r.status == "active" and can?(@current_scope, :delete_records)}
              phx-submit="cancel"
              class="inline-flex"
            >
              <input type="hidden" name="record_id" value={r.id} />
              <input type="hidden" name="reason" value="Entered in error" />
              <.button
                type="submit"
                size="sm"
                variant="ghost"
                data-confirm={"Cancel #{r.number}? Its invoices become unpaid again."}
              >Cancel</.button>
            </form>
          </:action>
        </.record_table>

        <.empty_state
          :if={@receipts == []}
          icon="hero-banknotes"
          title="No receipts yet"
          message="Record money received against credit sales to track who owes you."
        />
      </div>
    </Layouts.app>
    """
  end
end
