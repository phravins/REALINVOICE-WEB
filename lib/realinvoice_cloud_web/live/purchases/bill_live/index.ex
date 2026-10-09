defmodule RealinvoiceCloudWeb.Purchases.BillLive.Index do
  @moduledoc "Bills received from vendors: what was bought, the GST on it, and what is still to pay."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_purchases}}

  alias RealinvoiceCloud.Purchases

  @filter_keys ~w(q status from to vendor_id)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Purchases.subscribe()
    {:ok, assign(socket, :page_title, "Purchase bills")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters =
      params |> Map.take(@filter_keys) |> Enum.reject(fn {_, v} -> v == "" end) |> Map.new()

    {:noreply, socket |> assign(:filters, filters) |> load()}
  end

  defp load(socket) do
    bills = Purchases.list_bills(socket.assigns.filters)
    open = Enum.reject(bills, &(&1.status == "cancelled"))

    socket
    |> assign(:bills, bills)
    |> assign(:total, sum(open, & &1.grand_total))
    |> assign(:owed, sum(open, &Purchases.bill_outstanding/1))
    |> assign(
      :input_gst,
      sum(
        Enum.filter(open, & &1.itc_eligible),
        &(&1.cgst |> Decimal.add(&1.sgst) |> Decimal.add(&1.igst))
      )
    )
  end

  defp sum(list, fun), do: Enum.reduce(list, Decimal.new("0.00"), &Decimal.add(&2, fun.(&1)))

  @impl true
  def handle_event("filter", params, socket) do
    filters = params |> Map.take(@filter_keys) |> Enum.reject(fn {_, v} -> v == "" end)
    {:noreply, push_patch(socket, to: ~p"/bills?#{filters}", replace: true)}
  end

  @impl true
  def handle_info(_message, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:bills}
      title="Purchase bills"
      subtitle="Bills received from vendors"
    >
      <:actions>
        <.link :if={can?(@current_scope, :manage_purchases)} navigate={~p"/bills/new"}>
          <.button size="sm"><.icon name="hero-plus" class="mr-1.5 size-4" /> Record bill</.button>
        </.link>
      </:actions>
      
      <div class="space-y-5">
        <form
          id="bill-filters"
          phx-change="filter"
          phx-submit="filter"
          class="flex flex-wrap items-end gap-3"
        >
          <input
            :if={@filters["vendor_id"]}
            type="hidden"
            name="vendor_id"
            value={@filters["vendor_id"]}
          />
          <div class="min-w-56 flex-1 space-y-1.5">
            <.label for="bill-q">Search</.label>
            
            <.input
              id="bill-q"
              name="q"
              value={@filters["q"]}
              placeholder="Vendor, bill or reference number"
              phx-debounce="300"
            />
          </div>
          
          <div class="space-y-1.5">
            <.label for="bill-from">From</.label>
             <.input id="bill-from" type="date" name="from" value={@filters["from"]} />
          </div>
          
          <div class="space-y-1.5">
            <.label for="bill-to">To</.label>
             <.input id="bill-to" type="date" name="to" value={@filters["to"]} />
          </div>
          
          <div class="space-y-1.5">
            <.label for="bill-status">Status</.label>
            
            <.select_input id="bill-status" name="status" value={@filters["status"]} prompt="All">
              <option value="open" selected={@filters["status"] == "open"}>Open</option>
              
              <option value="cancelled" selected={@filters["status"] == "cancelled"}>
                Cancelled
              </option>
            </.select_input>
          </div>
        </form>
        
        <p class="text-sm text-muted-foreground">
          {length(@bills)} {if length(@bills) == 1, do: "bill", else: "bills"} ·
          Bills received {money(@total)} · input GST {money(@input_gst)} ·
          <span class="font-medium text-foreground">Vendors to pay {money(@owed)}</span>
        </p>
        
        <.record_table :if={@bills != []} id="bills" rows={@bills} row_id={&"bill-#{&1.id}"}>
          <:col :let={b} label="Reference">
            <.link
              navigate={~p"/bills/#{b}"}
              class={["font-medium hover:underline", b.status == "cancelled" && "line-through"]}
            >
              {b.reference}
            </.link>
          </:col>
          
          <:col :let={b} label="Vendor bill">{b.bill_no}</:col>
          
          <:col :let={b} label="Date" class="whitespace-nowrap">{date(b.bill_date)}</:col>
          
          <:col :let={b} label="Vendor">{b.vendor.name}</:col>
          
          <:col :let={b} label="GST" align="right">
            {money(b.cgst |> Decimal.add(b.sgst) |> Decimal.add(b.igst))}
          </:col>
          
          <:col :let={b} label="Total" align="right">{money(b.grand_total)}</:col>
          
          <:col :let={b} label="To pay" align="right">
            <span :if={b.status == "cancelled"} class="text-xs text-destructive">Cancelled</span>
            <span
              :if={b.status != "cancelled" and Decimal.eq?(Purchases.bill_outstanding(b), 0)}
              class="text-muted-foreground"
            >Paid</span>
            <span
              :if={b.status != "cancelled" and Decimal.gt?(Purchases.bill_outstanding(b), 0)}
              class="font-medium"
            >
              {money(Purchases.bill_outstanding(b))}
            </span>
          </:col>
        </.record_table>
        
        <.empty_state
          :if={@bills == []}
          icon="hero-inbox-arrow-down"
          title="No purchase bills"
          message="Record a vendor's bill to track what you owe and the GST you can claim."
        />
      </div>
    </Layouts.app>
    """
  end
end
