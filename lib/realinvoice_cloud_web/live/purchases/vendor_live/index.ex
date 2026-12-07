defmodule RealinvoiceCloudWeb.Purchases.VendorLive.Index do
  @moduledoc "The vendors the business buys from, with what is owed to each."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_purchases}}

  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.Payables

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "Vendors")}

  @impl true
  def handle_params(params, _uri, socket) do
    q = params["q"] || ""

    owed =
      Payables.open_items()
      |> Enum.group_by(& &1.vendor.id)
      |> Map.new(fn {id, rows} ->
        {id, Enum.reduce(rows, Decimal.new(0), &Decimal.add(&2, &1.outstanding))}
      end)

    {:noreply,
     socket
     |> assign(:q, q)
     |> assign(:vendors, Purchases.list_vendors(%{q: q}))
     |> assign(:owed, owed)}
  end

  @impl true
  def handle_event("filter", %{"q" => q}, socket) do
    {:noreply, push_patch(socket, to: ~p"/vendors?#{[q: q]}", replace: true)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    vendor = Purchases.get_vendor!(id)

    case Purchases.delete_vendor(socket.assigns.current_scope, vendor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(:vendors, Purchases.list_vendors(%{q: socket.assigns.q}))
         |> put_flash(:info, "#{vendor.name} deleted.")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "#{vendor.name} has bills or payments and is kept.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:vendors}
      title="Vendors"
      subtitle="Who the business buys from, and what is still owed"
      flush
    >
      <:actions>
        <.link :if={can?(@current_scope, :manage_purchases)} navigate={~p"/vendors/new"}>
          <.button size="sm"><.icon name="hero-plus" class="mr-1.5 size-4" /> New vendor</.button>
        </.link>
      </:actions>

      <div>
        <form id="vendor-filters" phx-change="filter" phx-submit="filter" class="viewbar-row">
          <label class="search min-w-48 max-w-md flex-1">
            <.icon name="hero-magnifying-glass" />
            <.input
              name="q"
              value={@q}
              placeholder="Name, GSTIN or phone"
              aria-label="Search"
              class="input-sm"
              phx-debounce="300"
            />
          </label>
        </form>

        <.record_table
          :if={@vendors != []}
          id="vendors"
          rows={@vendors}
          row_id={&"vendor-#{&1.id}"}
        >
          <:col :let={v} label="Vendor">
            <.link navigate={~p"/bills?#{[vendor_id: v.id]}"} class="font-medium hover:underline">
              {v.name}
            </.link>
            <span :if={!v.active} class="ml-1.5 text-xs text-tertiary-foreground">inactive</span>
          </:col>

          <:col :let={v} label="GSTIN">{v.gstin || "Unregistered"}</:col>

          <:col :let={v} label="State">{v.state}</:col>

          <:col :let={v} label="Terms">{v.payment_terms_days} days</:col>

          <:col :let={v} label="Vendors to pay" align="right">
            {money(Map.get(@owed, v.id, Decimal.new(0)))}
          </:col>

          <:action :let={v}>
            <.row_actions
              edit_path={~p"/vendors/#{v}/edit"}
              record_id={v.id}
              label={"vendor #{v.name}"}
              confirmation={"Delete #{v.name}? Vendors with bills or payments are kept."}
              editable={can?(@current_scope, :manage_purchases)}
              deletable={can?(@current_scope, :delete_records)}
            />
          </:action>
        </.record_table>

        <.empty_state
          :if={@vendors == []}
          icon="hero-building-storefront"
          title="No vendors yet"
          message="Add the businesses you buy from to start recording their bills."
        />
      </div>
    </Layouts.app>
    """
  end
end
