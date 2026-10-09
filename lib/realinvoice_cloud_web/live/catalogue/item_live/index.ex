defmodule RealinvoiceCloudWeb.Catalogue.ItemLive.Index do
  @moduledoc """
  The catalogue: what the desks have synced up, plus the office's own items.

  A row opens the item for correction; "New item" adds one to the office's
  catalogue under the cloud desk. Each row also shows the price a customer
  actually pays — rate plus GST — because that is the number people ask about.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_catalogue}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Catalogue
  alias RealinvoiceCloud.Gst.Tax

  @filter_keys ~w(q node)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Items")
     |> assign(:nodes, Sales.list_store_nodes())}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = Map.take(params, @filter_keys)
    items = Catalogue.list_items(filters)

    {:noreply,
     socket
     |> assign(:filters, filters)
     |> assign(:filtered?, Enum.any?(filters, fn {_k, v} -> v != "" end))
     |> assign(:items, items)
     |> assign(:count, length(items))}
  end

  @impl true
  def handle_event("filter", params, socket) do
    filters =
      params
      |> Map.take(@filter_keys)
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    {:noreply, push_patch(socket, to: ~p"/items?#{filters}", replace: true)}
  end

  def handle_event("clear_filters", _params, socket) do
    {:noreply, push_patch(socket, to: ~p"/items")}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Catalogue.delete_item(socket.assigns.current_scope, id) do
      {:ok, _item} ->
        items = Catalogue.list_items(socket.assigns.filters)

        {:noreply,
         socket
         |> assign(items: items, count: length(items))
         |> put_flash(:info, "Item deleted.")}

      {:error, :not_found} ->
        items = Catalogue.list_items(socket.assigns.filters)

        {:noreply,
         socket
         |> assign(items: items, count: length(items))
         |> put_flash(:info, "Item already deleted.")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, _changeset} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "This item is used on an invoice or credit note and cannot be deleted."
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:items}
      title="Items"
      subtitle="The catalogue your billing desks bill against"
    >
      <:actions>
        <.link navigate={~p"/items/new"}>
          <.button size="sm">
            <.icon name="hero-plus" class="mr-1.5 size-4" /> New item
          </.button>
        </.link>
      </:actions>
      
      <div class="space-y-6">
        <form
          id="item-filters"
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
              placeholder="Item code or description"
              phx-debounce="300"
            />
          </div>
          
          <div class="space-y-1.5">
            <.label for="filter-node">Node</.label>
            
            <.select_input id="filter-node" name="node" value={@filters["node"]} prompt="All nodes">
              <option :for={node <- @nodes} value={node} selected={@filters["node"] == node}>
                {node}
              </option>
            </.select_input>
          </div>
          
          <.button :if={@filtered?} type="button" variant="ghost" phx-click="clear_filters">
            Clear
          </.button>
        </form>
        
        <p class="text-sm text-muted-foreground">
          {@count} {if @count == 1, do: "item", else: "items"}
        </p>
        
        <div :if={@count > 0} class="relative overflow-x-auto">
          <.table>
            <.table_header>
              <.table_row>
                <.table_head class="font-normal text-tertiary-foreground">Code</.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">Description</.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">HSN/SAC</.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">UOM</.table_head>
                
                <.table_head class="text-right font-normal text-tertiary-foreground">
                  Rate
                </.table_head>
                
                <.table_head class="text-right font-normal text-tertiary-foreground">Tax</.table_head>
                
                <.table_head class="text-right font-normal text-tertiary-foreground">
                  Incl. GST
                </.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">Node</.table_head>
                
                <.table_head class="w-24"><span class="sr-only">Actions</span></.table_head>
              </.table_row>
            </.table_header>
            
            <.table_body>
              <.table_row
                :for={item <- @items}
                id={"item-#{item.id}"}
              >
                <.table_cell class="font-medium whitespace-nowrap">
                  <.link navigate={~p"/items/#{item}/edit"} class="hover:underline">
                    {item.item_code}
                  </.link>
                </.table_cell>
                
                <.table_cell>{item.description || "—"}</.table_cell>
                
                <.table_cell class="tabular-nums">
                  <span :if={item.hsn_sac}>{item.hsn_sac}</span>
                  <span
                    :if={!item.hsn_sac}
                    class="text-xs text-destructive"
                    title="Rule 46 requires an HSN/SAC code on a tax invoice"
                  >
                    Missing
                  </span>
                </.table_cell>
                
                <.table_cell>{item.uom || "—"}</.table_cell>
                
                <.table_cell class="text-right whitespace-nowrap">{money(item.rate)}</.table_cell>
                
                <.table_cell class="text-right whitespace-nowrap">
                  {percent(item.tax_rate)}
                </.table_cell>
                
                <.table_cell class="text-right whitespace-nowrap text-muted-foreground">
                  {money(price_with_tax(item))}
                </.table_cell>
                
                <.table_cell>
                  <.badge variant="secondary">{item.store_node_id}</.badge>
                </.table_cell>
                
                <.table_cell>
                  <.row_actions
                    edit_path={~p"/items/#{item}/edit"}
                    record_id={item.id}
                    label={"item #{item.item_code}"}
                    confirmation={"Delete #{item.item_code}? Items used on invoices or credit notes cannot be deleted. Synced records may return on the next desk sync."}
                    editable={can?(@current_scope, :manage_catalogue)}
                    deletable={can?(@current_scope, :delete_records)}
                  />
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>
        
        <.empty_state
          :if={@count == 0}
          icon="hero-cube"
          title={if @filtered?, do: "No matching items", else: "No items yet"}
          message={
            if @filtered?,
              do: "No item matches this search.",
              else: "Your catalogue will appear here once your billing desks start syncing."
          }
        >
          You can also add one yourself with <strong>New item</strong>.
        </.empty_state>
      </div>
    </Layouts.app>
    """
  end

  # One unit at the catalogue rate, with GST, priced exactly as an invoice line
  # would be — so this column and the invoice form can never disagree.
  defp price_with_tax(item) do
    priced = Tax.price_line(%{qty: 1, rate: item.rate, tax_rate: item.tax_rate})
    Decimal.add(priced.line_total, priced.tax)
  end
end
