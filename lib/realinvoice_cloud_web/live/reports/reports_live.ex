defmodule RealinvoiceCloudWeb.Reports.ReportsLive do
  @moduledoc """
  Reports and exports: who has to pay us, whom we have to pay (both aged), and
  the registers the accountant asks for, downloadable for any period.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_reports}}

  alias RealinvoiceCloud.Analytics.Ageing
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Exports.Registers
  alias RealinvoiceCloud.Purchases.Payables
  alias RealinvoiceCloud.Sales.Receivables

  @tabs [
    {"receivables", "Receivables"},
    {"payables", "Payables"},
    {"exports", "Registers & exports"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Reports") |> assign(:tabs, @tabs)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    today = Date.utc_today()

    tab =
      if params["tab"] in Enum.map(@tabs, &elem(&1, 0)), do: params["tab"], else: "receivables"

    from = parse(params["from"]) || FinancialYear.start_of(today)
    to = parse(params["to"]) || today

    {:noreply,
     socket
     |> assign(tab: tab, from: from, to: to, today: today)
     |> load(tab)}
  end

  defp load(socket, "receivables") do
    rows = Receivables.open_items(socket.assigns.today)

    socket
    |> assign(:rows, rows)
    |> assign(:groups, Receivables.by_customer(rows))
    |> assign(:ageing, Ageing.totals(rows))
  end

  defp load(socket, "payables") do
    rows = Payables.open_items(socket.assigns.today)

    socket
    |> assign(:rows, rows)
    |> assign(:groups, Payables.by_vendor(rows))
    |> assign(:ageing, Ageing.totals(rows))
  end

  defp load(socket, "exports"), do: socket

  @impl true
  def handle_event("period", %{"from" => from, "to" => to}, socket) do
    {:noreply, push_patch(socket, to: ~p"/reports?#{[tab: "exports", from: from, to: to]}")}
  end

  defp parse(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp parse(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:reports}
      title="Reports & exports"
      subtitle="Money pending, vendors to pay, and registers for your accountant"
    >
      <nav id="report-tabs" class="mb-6 flex gap-1 border-b border-border">
        <.link
          :for={{key, label} <- @tabs}
          id={"tab-#{key}"}
          patch={~p"/reports?#{[tab: key]}"}
          data-active={to_string(@tab == key)}
          class="-mb-px border-b-2 border-transparent px-3 py-2 text-sm text-muted-foreground hover:text-foreground data-[active=true]:border-primary data-[active=true]:font-medium data-[active=true]:text-foreground"
        >
          {label}
        </.link>
      </nav>
      
      <%= if @tab in ["receivables", "payables"] do %>
        <div class="space-y-6">
          <div class="grid gap-3 sm:grid-cols-3 lg:grid-cols-6">
            <div class="rounded-lg border border-border p-3 lg:col-span-1">
              <p class="text-xs text-tertiary-foreground">
                {if @tab == "receivables", do: "Money pending", else: "Vendors to pay"}
              </p>
              
              <p id="ageing-total" class="text-base font-semibold tabular-nums">
                {money(@ageing.total)}
              </p>
            </div>
            
            <div :for={{key, label} <- Ageing.buckets()} class="rounded-lg border border-border p-3">
              <p class="text-xs text-tertiary-foreground">{label}</p>
              
              <p class={[
                "text-base font-semibold tabular-nums",
                (key in [:d90, :over90] and Decimal.gt?(@ageing[key], 0)) && "text-destructive"
              ]}>
                {money(@ageing[key])}
              </p>
            </div>
          </div>
          
          <section>
            <.section_heading title={if @tab == "receivables", do: "By customer", else: "By vendor"} />
            <.record_table :if={@groups != []} id={"#{@tab}-groups"} rows={@groups}>
              <:col :let={g} label={if @tab == "receivables", do: "Customer", else: "Vendor"}>
                {if @tab == "receivables", do: g.customer.name, else: g.vendor.name}
                <span class="ml-1 text-xs text-tertiary-foreground">{g.count} open</span>
              </:col>
              
              <:col :let={g} :for={{key, label} <- Ageing.buckets()} label={label} align="right">
                {money(g.ageing[key])}
              </:col>
              
              <:col :let={g} label="Total" align="right">
                <span class="font-medium">{money(g.ageing.total)}</span>
              </:col>
            </.record_table>
            
            <p :if={@groups == []} class="text-sm text-muted-foreground">Nothing outstanding.</p>
          </section>
          
          <section :if={@rows != []}>
            <.section_heading title="Open documents, oldest due first" />
            <.record_table id={"#{@tab}-items"} rows={@rows}>
              <:col :let={r} label="Document">
                <%= if @tab == "receivables" do %>
                  <.link navigate={~p"/invoices/#{r.invoice}"} class="hover:underline">{r.invoice.invoice_no}</.link>
                <% else %>
                  <.link navigate={~p"/bills/#{r.bill}"} class="hover:underline">{r.bill.reference}</.link>
                <% end %>
              </:col>
              
              <:col :let={r} label={if @tab == "receivables", do: "Customer", else: "Vendor"}>
                {if @tab == "receivables", do: r.customer.name, else: r.vendor.name}
              </:col>
              
              <:col :let={r} label="Due">{date(r.due)}</:col>
              
              <:col :let={r} label="Overdue" align="right">
                {if r.days_overdue > 0, do: "#{r.days_overdue} days", else: "—"}
              </:col>
              
              <:col :let={r} label="Outstanding" align="right">{money(r.outstanding)}</:col>
            </.record_table>
          </section>
        </div>
      <% else %>
        <div class="max-w-3xl space-y-6">
          <form id="export-period" phx-change="period" class="flex flex-wrap items-end gap-3">
            <div class="space-y-1.5">
              <.label for="exp-from">From</.label><.input
                id="exp-from"
                type="date"
                name="from"
                value={Date.to_iso8601(@from)}
              />
            </div>
            
            <div class="space-y-1.5">
              <.label for="exp-to">To</.label><.input
                id="exp-to"
                type="date"
                name="to"
                value={Date.to_iso8601(@to)}
              />
            </div>
          </form>
          
          <%= if can?(@current_scope, :export) do %>
            <ul class="divide-y divide-border rounded-lg border border-border">
              <li
                :for={{key, label} <- Registers.registers()}
                class="flex items-center justify-between px-4 py-2.5 text-sm"
              >
                <span>{label}</span>
                <a
                  id={"export-#{key}"}
                  href={
                    ~p"/exports/#{key}?#{[from: Date.to_iso8601(@from), to: Date.to_iso8601(@to)]}"
                  }
                  class="text-primary hover:underline"
                >Download CSV</a>
              </li>
            </ul>
            
            <a
              id="export-all"
              href={~p"/exports/all.zip?#{[from: Date.to_iso8601(@from), to: Date.to_iso8601(@to)]}"}
            >
              <.button><.icon name="hero-archive-box-arrow-down" class="mr-1.5 size-4" />
              Download everything (ZIP)</.button>
            </a>
            
            <p class="text-xs text-tertiary-foreground">
              The ZIP holds every register above and the GSTR-1 working papers for the period. Amounts are plain numbers; dates are DD-MM-YYYY.
            </p>
          <% else %>
            <p class="text-sm text-muted-foreground">
              Your role can view reports but not export them.
            </p>
          <% end %>
        </div>
      <% end %>
    </Layouts.app>
    """
  end
end
