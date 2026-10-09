defmodule RealinvoiceCloudWeb.Sales.CustomerLive.Index do
  @moduledoc """
  The customer book: what the desks have sent up, plus whatever the office has
  recorded itself.

  A row leads to that customer's page, where their details and everything billed
  to them live. Who owns a record is visible in the Node column — see
  `RealinvoiceCloud.Sales` for why a record typed here is filed under its own
  desk id rather than under a null.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_sales}}

  alias RealinvoiceCloud.Sales

  @filter_keys ~w(q node)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Customers")
     |> assign(:nodes, Sales.list_store_nodes())}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = Map.take(params, @filter_keys)
    customers = Sales.list_customers(filters)

    {:noreply,
     socket
     |> assign(:filters, filters)
     |> assign(:filtered?, Enum.any?(filters, fn {_k, v} -> v != "" end))
     |> assign(:customers, customers)
     |> assign(:count, length(customers))}
  end

  @impl true
  def handle_event("filter", params, socket) do
    filters =
      params
      |> Map.take(@filter_keys)
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> Map.new()

    {:noreply, push_patch(socket, to: ~p"/customers?#{filters}", replace: true)}
  end

  def handle_event("clear_filters", _params, socket) do
    {:noreply, push_patch(socket, to: ~p"/customers")}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Sales.delete_customer(socket.assigns.current_scope, id) do
      {:ok, _customer} ->
        customers = Sales.list_customers(socket.assigns.filters)

        {:noreply,
         socket
         |> assign(customers: customers, count: length(customers))
         |> put_flash(:info, "Customer deleted.")}

      {:error, :not_found} ->
        customers = Sales.list_customers(socket.assigns.filters)

        {:noreply,
         socket
         |> assign(customers: customers, count: length(customers))
         |> put_flash(:info, "Customer already deleted.")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, _changeset} ->
        {:noreply,
         put_flash(socket, :error, "This customer is used on an invoice and cannot be deleted.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:customers}
      title="Customers"
      subtitle="Customer records synced up from your billing desks"
    >
      <:actions>
        <.link navigate={~p"/customers/new"}>
          <.button size="sm">
            <.icon name="hero-plus" class="mr-1.5 size-4" /> New customer
          </.button>
        </.link>
      </:actions>
      
      <div class="space-y-6">
        <form
          id="customer-filters"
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
              placeholder="Name, GSTIN or mobile"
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
          {@count} {if @count == 1, do: "customer", else: "customers"}
        </p>
        
        <div :if={@count > 0} class="relative overflow-x-auto">
          <.table>
            <.table_header>
              <.table_row>
                <.table_head class="font-normal text-tertiary-foreground">Name</.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">GSTIN</.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">
                  Place of supply
                </.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">Mobile</.table_head>
                
                <.table_head class="font-normal text-tertiary-foreground">Node</.table_head>
                
                <.table_head class="w-24"><span class="sr-only">Actions</span></.table_head>
              </.table_row>
            </.table_header>
            
            <.table_body>
              <.table_row
                :for={customer <- @customers}
                id={"customer-#{customer.id}"}
              >
                <.table_cell class="font-medium">
                  <.link navigate={~p"/customers/#{customer}"} class="hover:underline">
                    {customer.name}
                  </.link>
                </.table_cell>
                
                <.table_cell class="whitespace-nowrap">{customer.gstin || "—"}</.table_cell>
                
                <.table_cell>{customer.place_of_supply || "—"}</.table_cell>
                
                <.table_cell class="whitespace-nowrap">{customer.mobile || "—"}</.table_cell>
                
                <.table_cell>
                  <.badge variant="secondary">{customer.store_node_id}</.badge>
                </.table_cell>
                
                <.table_cell>
                  <.row_actions
                    edit_path={~p"/customers/#{customer}/edit"}
                    record_id={customer.id}
                    label={"customer #{customer.name}"}
                    confirmation={"Delete #{customer.name}? Customers used on invoices cannot be deleted. Synced records may return on the next desk sync."}
                    editable={can?(@current_scope, :manage_sales)}
                    deletable={can?(@current_scope, :delete_records)}
                  />
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>
        
        <.empty_state
          :if={@count == 0}
          icon="hero-users"
          title={if @filtered?, do: "No matching customers", else: "No customers yet"}
          message={
            if @filtered?,
              do: "No customer matches this search.",
              else: "Customers will appear here once your billing desks start syncing."
          }
        >
          You can also record one yourself with <strong>New customer</strong>.
        </.empty_state>
      </div>
    </Layouts.app>
    """
  end
end
