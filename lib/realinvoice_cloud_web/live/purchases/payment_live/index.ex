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
    {:noreply, socket |> assign(:q, q) |> load()}
  end

  defp load(socket) do
    payments = Purchases.list_payments(%{q: socket.assigns.q})

    total =
      payments
      |> Enum.filter(&(&1.status == "active"))
      |> Enum.reduce(Decimal.new("0.00"), &Decimal.add(&2, &1.amount))

    socket
    |> assign(:payments, payments)
    |> assign(:total, total)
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
         |> load()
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
      subtitle="Money out — paid to vendors against purchase bills"
      flush
    >
      <:actions>
        <.link :if={can?(@current_scope, :manage_purchases)} navigate={~p"/payments/new"}>
          <.button size="sm"><.icon name="hero-plus" class="mr-1.5 size-4" /> Record payment</.button>
        </.link>
      </:actions>

      <div>
        <.money_flow_note id="payments-intro" class="m-2" direction="out">
          <span class="font-medium text-foreground">Money out.</span>
          Record money <strong class="font-medium text-foreground">you paid a vendor</strong>
          against their purchase bills — stock, rent, services, utilities. Any TDS you deduct
          from the vendor is entered here too.
          Received money from a customer instead?
          <.link
            :if={can?(@current_scope, :view_sales)}
            navigate={~p"/receipts"}
            class="font-medium text-primary hover:underline"
          >
            Use receipts →
          </.link>
        </.money_flow_note>

        <form id="payment-filters" phx-change="filter" phx-submit="filter" class="viewbar-row">
          <label class="search min-w-48 max-w-md flex-1">
            <.icon name="hero-magnifying-glass" />
            <.input
              name="q"
              value={@q}
              placeholder="Vendor or payment number"
              aria-label="Search"
              class="input-sm"
              phx-debounce="300"
            />
          </label>
        </form>

        <p class="viewbar tnum text-ink-2">
          {length(@payments)} {if length(@payments) == 1, do: "payment", else: "payments"} ·
          <span class="font-medium text-foreground">Money paid {money(@total)}</span>
        </p>

        <.record_table
          :if={@payments != []}
          id="payments"
          rows={@payments}
          row_id={&"payment-#{&1.id}"}
        >
          <:col :let={p} label="Payment No">
            <span class={["font-medium", p.status == "cancelled" && "line-through"]}>{p.number}</span>
            <span :if={p.status == "cancelled"} class="ml-1 text-xs text-destructive">cancelled</span>
          </:col>

          <:col :let={p} label="Date" class="whitespace-nowrap">{date(p.date)}</:col>

          <:col :let={p} label="Paid to">{p.vendor.name}</:col>

          <:col :let={p} label="Mode">{p.mode}{if p.reference, do: " · #{p.reference}"}</:col>

          <:col :let={p} label="Against bills">
            <span class="text-xs text-muted-foreground">
              {p.allocations |> Enum.map_join(", ", & &1.purchase_bill.bill_no)}
            </span>
          </:col>

          <:col :let={p} label="TDS deducted by you" align="right">{money(p.tds_amount)}</:col>

          <:col :let={p} label="Amount paid" align="right">
            <span class={["font-medium", p.status == "active" && "text-chart-1"]}>
              −{money(p.amount)}
            </span>
          </:col>

          <:action :let={p}>
            <form
              :if={p.status == "active" and can?(@current_scope, :delete_records)}
              phx-submit="cancel"
              class="inline-flex justify-end"
            >
              <input type="hidden" name="record_id" value={p.id} />
              <input type="hidden" name="reason" value="Entered in error" />
              <.button
                type="submit"
                size="icon"
                variant="ghost"
                class="size-7 text-muted-foreground hover:bg-destructive/10 hover:text-destructive"
                aria-label={"Cancel payment #{p.number}"}
                title="Cancel payment"
                data-confirm={"Cancel #{p.number}? Its bills become unpaid again."}
                data-confirm-tone="danger"
                data-confirm-ok="Cancel payment"
              >
                <.icon name="hero-x-circle" class="size-4" />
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
