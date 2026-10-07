defmodule RealinvoiceCloudWeb.Purchases.PaymentLive.Index do
  @moduledoc "Money paid to vendors, and which bills each payment settled."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_purchases}}

  alias RealinvoiceCloud.Purchases

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Vendor payments")}

  @impl true
  def handle_params(params, _uri, socket) do
    q = params["q"] || ""
    {:noreply, socket |> assign(:q, q) |> assign(:payments, Purchases.list_payments(%{q: q}))}
  end

  @impl true
  def handle_event("filter", %{"q" => q}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/payments?#{[q: q]}", replace: true)}

  def handle_event("cancel", %{"record_id" => id, "reason" => reason}, socket) do
    payment = Purchases.get_payment!(id)

    case Purchases.cancel_payment(socket.assigns.current_scope, payment, reason) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:payments, Purchases.list_payments(%{q: socket.assigns.q}))
         |> put_flash(:info, "Payment #{payment.number} cancelled; its bills are open again.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:payments}
      title="Vendor payments"
      subtitle="Money paid out, set against purchase bills"
    >
      <:actions>
        <.link :if={can?(@current_scope, :manage_purchases)} navigate={~p"/payments/new"}>
          <.button size="sm"><.icon name="hero-plus" class="mr-1.5 size-4" /> Record payment</.button>
        </.link>
      </:actions>

      <div class="space-y-5">
        <form id="payment-filters" phx-change="filter" phx-submit="filter" class="max-w-md">
          <.input name="q" value={@q} placeholder="Vendor or payment number" phx-debounce="300" />
        </form>

        <.record_table
          :if={@payments != []}
          id="payments"
          rows={@payments}
          row_id={&"payment-#{&1.id}"}
        >
          <:col :let={p} label="Payment">
            <span class={["font-medium", p.status == "cancelled" && "line-through"]}>{p.number}</span>
            <span :if={p.status == "cancelled"} class="ml-1 text-xs text-destructive">cancelled</span>
          </:col>
          <:col :let={p} label="Date" class="whitespace-nowrap">{date(p.date)}</:col>
          <:col :let={p} label="Vendor">{p.vendor.name}</:col>
          <:col :let={p} label="Mode">{p.mode}{if p.reference, do: " · #{p.reference}"}</:col>
          <:col :let={p} label="Bills settled">
            <span class="text-xs text-muted-foreground">
              {p.allocations |> Enum.map_join(", ", & &1.purchase_bill.bill_no)}
            </span>
          </:col>
          <:col :let={p} label="TDS" align="right">{money(p.tds_amount)}</:col>
          <:col :let={p} label="Paid" align="right">{money(p.amount)}</:col>
          <:action :let={p}>
            <form
              :if={p.status == "active" and can?(@current_scope, :delete_records)}
              phx-submit="cancel"
              class="inline-flex gap-1"
            >
              <input type="hidden" name="record_id" value={p.id} />
              <input type="hidden" name="reason" value="Entered in error" />
              <.button
                type="submit"
                size="sm"
                variant="ghost"
                data-confirm={"Cancel #{p.number}? Its bills become unpaid again."}
              >
                Cancel
              </.button>
            </form>
          </:action>
        </.record_table>

        <.empty_state
          :if={@payments == []}
          icon="hero-arrow-up-right"
          title="No payments yet"
          message="Record what you pay vendors to keep payables right."
        />
      </div>
    </Layouts.app>
    """
  end
end
