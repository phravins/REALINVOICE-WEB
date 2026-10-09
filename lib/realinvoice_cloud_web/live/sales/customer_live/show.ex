defmodule RealinvoiceCloudWeb.Sales.CustomerLive.Show do
  @moduledoc """
  One customer: their details, and everything billed to them.

  The invoice figures here are net of credit notes, like everywhere else — what
  a customer has actually been billed is the gross less what was credited back.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_sales}}

  alias RealinvoiceCloud.Sales

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    customer = Sales.get_customer!(id)
    invoices = Sales.list_invoices_for_customer(customer.id)

    {:ok,
     socket
     |> assign(:page_title, customer.name)
     |> assign(:customer, customer)
     |> assign(:invoices, invoices)
     |> assign(:billed, sum(invoices, & &1.grand_total))
     |> assign(:credited, sum(invoices, &Sales.credited_total/1))}
  end

  defp sum(invoices, fun) do
    Enum.reduce(invoices, Decimal.new("0.00"), fn invoice, acc ->
      Decimal.add(acc, fun.(invoice))
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:customers}
      title={@customer.name}
      subtitle={"Customer on the #{@customer.store_node_id} desk"}
    >
      <:actions>
        <.link navigate={~p"/customers/#{@customer}/edit"}>
          <.button variant="ghost" size="sm">
            <.icon name="hero-pencil-square" class="mr-1.5 size-4" /> Edit
          </.button>
        </.link>
        
        <.link navigate={~p"/customers"}>
          <.button variant="ghost" size="sm">
            <.icon name="hero-arrow-left" class="mr-1.5 size-4" /> All customers
          </.button>
        </.link>
      </:actions>
      
      <div class="max-w-4xl space-y-12">
        <section>
          <.section_heading title="Details" />
          <.detail_list>
            <:row label="Name">{@customer.name}</:row>
            
            <:row label="GSTIN">{@customer.gstin || "—"}</:row>
            
            <:row label="Place of supply">{@customer.place_of_supply || "—"}</:row>
            
            <:row label="Mobile">{@customer.mobile || "—"}</:row>
            
            <:row label="Recorded at">
              <.badge variant="secondary">{@customer.store_node_id}</.badge>
            </:row>
            
            <:row label="Added">{date(DateTime.to_date(@customer.inserted_at))}</:row>
          </.detail_list>
        </section>
        
        <section>
          <.section_heading
            title="Invoices"
            description="Everything billed to this customer, newest first, net of any credit notes."
          />
          <div :if={@invoices != []} class="mb-4 flex items-baseline justify-between gap-4 text-sm">
            <p class="text-muted-foreground">
              {length(@invoices)} {if length(@invoices) == 1, do: "invoice", else: "invoices"}
            </p>
            
            <p class="text-muted-foreground">
              <span :if={Decimal.gt?(@credited, 0)}>
                Billed {money(@billed)} less {money(@credited)} credited ·
              </span>
              Net
              <span class="font-medium text-foreground">
                {money(Decimal.sub(@billed, @credited))}
              </span>
            </p>
          </div>
          
          <div :if={@invoices != []} class="overflow-x-auto">
            <.table>
              <.table_header>
                <.table_row>
                  <.table_head class="font-normal text-tertiary-foreground">Invoice No</.table_head>
                  
                  <.table_head class="font-normal text-tertiary-foreground">Date</.table_head>
                  
                  <.table_head class="font-normal text-tertiary-foreground">Node</.table_head>
                  
                  <.table_head class="font-normal text-tertiary-foreground">Payment</.table_head>
                  
                  <.table_head class="text-right font-normal text-tertiary-foreground">
                    Grand Total
                  </.table_head>
                </.table_row>
              </.table_header>
              
              <.table_body>
                <.table_row :for={invoice <- @invoices}>
                  <.table_cell class="font-medium">
                    <.link navigate={~p"/invoices/#{invoice}"} class="hover:underline">
                      {invoice.invoice_no}
                    </.link>
                  </.table_cell>
                  
                  <.table_cell class="whitespace-nowrap">{date(invoice.date)}</.table_cell>
                  
                  <.table_cell>
                    <.badge variant="secondary">{invoice.store_node_id}</.badge>
                  </.table_cell>
                  
                  <.table_cell>{invoice.payment_type}</.table_cell>
                  
                  <.table_cell class="text-right font-medium whitespace-nowrap">
                    <span :if={!Sales.credited?(invoice)}>{money(invoice.grand_total)}</span>
                    <span :if={Sales.credited?(invoice)}>
                      {money(Sales.net_total(invoice))}
                      <span class="block text-xs font-normal text-muted-foreground line-through">
                        {money(invoice.grand_total)}
                      </span>
                    </span>
                  </.table_cell>
                </.table_row>
              </.table_body>
            </.table>
          </div>
          
          <.empty_state
            :if={@invoices == []}
            icon="hero-document-text"
            title="Nothing billed yet"
            message="No invoice has been raised for this customer."
          />
        </section>
      </div>
    </Layouts.app>
    """
  end
end
