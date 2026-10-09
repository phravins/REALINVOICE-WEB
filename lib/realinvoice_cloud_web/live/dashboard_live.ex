defmodule RealinvoiceCloudWeb.DashboardLive do
  @moduledoc """
  The back office landing page: live trading analytics across every billing desk.

  Revenue here is **net of credit notes** — what the business kept, not what it
  billed. The gross figure and what was credited are shown alongside whenever
  anything has been credited, so the netting is visible rather than silent.

  The page is live: every invoice, edit, deletion or credit note broadcast on
  the billing topic redraws it. A sync batch can broadcast hundreds of rows in a
  second, so refreshes are coalesced — the first message schedules one reload
  shortly after, and the rest ride along with it.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_dashboard}}

  import RealinvoiceCloudWeb.Charts

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Analytics.Dashboard
  alias RealinvoiceCloud.Company.FinancialYear

  # Configurable so the tests can redraw synchronously (0 = no coalescing).
  defp refresh_after_ms, do: Application.get_env(:realinvoice_cloud, :dashboard_refresh_ms, 500)

  @ranges [
    {"today", :today, "Today"},
    {"7d", :d7, "7 days"},
    {"30d", :d30, "30 days"},
    {"90d", :d90, "90 days"},
    {"fy", :fy, "This FY"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Sales.subscribe()
      RealinvoiceCloud.Purchases.subscribe()
    end

    {:ok,
     socket
     |> assign(:page_title, "Dashboard")
     |> assign(:ranges, @ranges)
     |> assign(:refresh_pending?, false)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {key, range, _label} =
      Enum.find(@ranges, Enum.at(@ranges, 2), fn {key, _, _} -> key == params["range"] end)

    {:noreply,
     socket
     |> assign(:range_key, key)
     |> assign(:range, range)
     |> load()}
  end

  @impl true
  def handle_info(:refresh, socket) do
    {:noreply, socket |> assign(:refresh_pending?, false) |> load()}
  end

  def handle_info({event, _record}, socket)
      when event in [
             :invoice_created,
             :invoice_updated,
             :credit_note_created,
             :receipt_saved,
             :bill_saved,
             :payment_saved
           ] do
    cond do
      socket.assigns.refresh_pending? ->
        {:noreply, socket}

      refresh_after_ms() == 0 ->
        {:noreply, load(socket)}

      true ->
        Process.send_after(self(), :refresh, refresh_after_ms())
        {:noreply, assign(socket, :refresh_pending?, true)}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket) do
    today = Date.utc_today()
    data = Dashboard.analytics(socket.assigns.range, today)

    socket
    |> assign(:data, data)
    |> assign(:today, today)
    |> assign(:summary, Dashboard.owner_summary(data.from, data.to, today))
    |> assign(:any_invoices?, Sales.any_invoices?())
    |> assign(:updated_at, Time.utc_now() |> Time.truncate(:second))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:dashboard}
      title="Dashboard"
      subtitle={"#{period_label(@data)} · #{FinancialYear.name(@today)}"}
    >
      <div :if={@any_invoices?} class="space-y-6">
        <div class="flex flex-wrap items-center justify-between gap-3">
          <nav
            id="range-tabs"
            aria-label="Period"
            class="inline-flex rounded-lg border border-border bg-muted/40 p-0.5"
          >
            <.link
              :for={{key, _range, label} <- @ranges}
              id={"range-#{key}"}
              patch={~p"/?#{[range: key]}"}
              aria-current={@range_key == key && "page"}
              data-active={to_string(@range_key == key)}
              class={[
                "rounded-md px-3 py-1 text-xs text-muted-foreground transition-colors hover:text-foreground",
                "data-[active=true]:bg-background data-[active=true]:font-medium",
                "data-[active=true]:text-foreground data-[active=true]:shadow-sm"
              ]}
            >
              {label}
            </.link>
          </nav>
          
          <p id="live-status" class="flex items-center gap-2 text-xs text-tertiary-foreground">
            <span class="live-dot size-2 rounded-full bg-chart-3" aria-hidden="true" />
            Live · updated {Calendar.strftime(@updated_at, "%H:%M:%S")} UTC
          </p>
        </div>
        
        <section id="owner-summary" aria-label="Your business at a glance">
          <div class="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
            <.question
              id="q-billed"
              label="Money billed"
              value={money(@summary.billed)}
              hint="net sales after credit notes"
            />
            <.question
              id="q-received"
              label="Money received"
              value={money(@summary.received)}
              hint="counter sales + customer receipts"
              href={~p"/receipts"}
            />
            <.question
              id="q-pending"
              label="Money pending"
              value={money(@summary.pending)}
              hint="customers owe you, today"
              href={~p"/reports?#{[tab: "receivables"]}"}
              tone={Decimal.gt?(@summary.pending, 0) && :attention}
            />
            <.question
              id="q-to-pay"
              label="Vendors to pay"
              value={money(@summary.to_pay)}
              hint={"bills received #{money_short(@summary.bills)} this period"}
              href={~p"/reports?#{[tab: "payables"]}"}
            />
            <.question
              id="q-gst-sales"
              label="GST on sales"
              value={money(@summary.gst_sales)}
              hint="output tax, after credit notes"
            />
            <.question
              id="q-gst-purchases"
              label="GST on purchases"
              value={money(@summary.gst_purchases)}
              hint="claimable input credit"
            />
            <.question
              id="q-gst-payable"
              label="Approx GST payable"
              value={money(@summary.gst_payable)}
              hint="estimate, not a return"
              href={~p"/gst"}
              tone={:primary}
            />
            <.question
              id="q-bills"
              label="Bills received"
              value={money(@summary.bills)}
              hint="purchase bills this period"
              href={~p"/bills"}
            />
          </div>
        </section>
         <%!-- KPI row --%>
        <div class="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          <.kpi
            id="kpi-revenue"
            label="Net revenue"
            value={money(@data.totals.revenue)}
            delta={delta(@data.totals.revenue, @data.previous.revenue)}
            hint={revenue_hint(@data.totals)}
          >
            <.sparkline values={Enum.map(@data.series, & &1.net)} />
          </.kpi>
          
          <.kpi
            id="kpi-invoices"
            label="Invoices"
            value={to_string(@data.totals.count)}
            delta={delta(@data.totals.count, @data.previous.count)}
            hint={"avg ticket #{average(@data.totals)}"}
          >
            <.sparkline values={Enum.map(@data.series, & &1.count)} />
          </.kpi>
          
          <.kpi
            id="kpi-gst"
            label="GST collected (net)"
            value={money(@data.gst.total)}
            hint={gst_hint(@data.gst)}
          />
          <.kpi
            id="kpi-credits"
            label="Credits issued"
            value={money(@data.totals.credited)}
            hint={"#{@data.totals.credit_note_count} #{pluralise(@data.totals.credit_note_count, "credit note")} · #{credit_rate(@data.totals)} of billing"}
          />
        </div>
         <%!-- Revenue trend --%>
        <.panel
          title="Daily net revenue"
          description={"#{date(hd(@data.series).date)} – #{date(List.last(@data.series).date)} · hover a day for its figures; the pale column is what was billed before credits"}
        >
          <.column_chart id="revenue-chart" points={@data.series} />
        </.panel>
        
        <div class="grid gap-6 lg:grid-cols-2">
          <.panel title="Revenue by desk" description="Which billing desk took the money.">
            <.hbar_list
              id="desk-chart"
              rows={
                Enum.map(@data.by_node, fn row ->
                  %{
                    label: row.node,
                    net: row.revenue,
                    meta: "#{row.count} #{pluralise(row.count, "invoice")}",
                    href:
                      ~p"/invoices?#{[node: row.node, from: Date.to_iso8601(@data.from), to: Date.to_iso8601(@data.to)]}"
                  }
                end)
              }
            />
          </.panel>
          
          <.panel
            title="Payment modes"
            description="Credits come off the mode of the invoice they correct."
          >
            <.donut
              id="payment-chart"
              rows={@data.by_payment}
              center_value={money_short(@data.totals.revenue)}
              center_label="net"
            />
          </.panel>
          
          <.panel
            title="Output GST"
            description="Tax charged on invoices, less tax reversed by credit notes."
          >
            <.stacked_bar
              id="gst-chart"
              parts={[
                {"CGST", @data.gst.cgst},
                {"SGST / UTGST", @data.gst.sgst},
                {"IGST", @data.gst.igst}
              ]}
            />
          </.panel>
          
          <.panel
            title="B2B vs B2C"
            description="Registered (GSTIN) against unregistered buyers — how GSTR-1 splits your sales."
          >
            <.donut
              id="registration-chart"
              rows={@data.registration}
              center_value={b2b_share(@data.registration)}
              center_label="B2B"
            />
          </.panel>
          
          <.panel title="Top customers" description="By net billing in this period.">
            <.hbar_list
              id="top-customers"
              rows={
                Enum.map(@data.top_customers, fn row ->
                  %{
                    label: row.label,
                    net: row.net,
                    meta: "#{row.count} #{pluralise(row.count, "invoice")}",
                    href: row.customer_id && ~p"/customers/#{row.customer_id}"
                  }
                end)
              }
            />
          </.panel>
          
          <.panel
            title="Top items"
            description="By taxable value (before GST), after credit-note lines."
          >
            <.hbar_list
              id="top-items"
              rows={
                Enum.map(@data.top_items, fn row ->
                  %{label: row.label, net: row.net, meta: row.hsn_sac && "HSN #{row.hsn_sac}"}
                end)
              }
            />
          </.panel>
        </div>
        
        <section>
          <.section_heading title="Shortcuts" />
          <div class="flex flex-wrap gap-2">
            <.link navigate={
              ~p"/invoices?#{[from: Date.to_iso8601(@today), to: Date.to_iso8601(@today)]}"
            }>
              <.button variant="outline" size="sm">Today's invoices</.button>
            </.link>
            
            <.link navigate={~p"/invoices/new"}>
              <.button variant="outline" size="sm">New invoice</.button>
            </.link>
            
            <.link navigate={~p"/reports"}>
              <.button variant="outline" size="sm">GST reports</.button>
            </.link>
            
            <.link navigate={~p"/customers"}>
              <.button variant="outline" size="sm">Customers</.button>
            </.link>
          </div>
        </section>
      </div>
      
      <.empty_state
        :if={!@any_invoices?}
        icon="hero-chart-bar-square"
        title="No data yet"
        message="This will populate once your billing desks start syncing."
      >
        Each desk pushes its invoices, customers and items up as it closes them.
        Until the first desk is connected there is nothing to show here.
      </.empty_state>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil
  attr :delta, :any, default: nil
  slot :inner_block

  defp kpi(assigns) do
    ~H"""
    <div id={@id} class="flex flex-col rounded-lg border border-border bg-card p-4">
      <div class="flex items-start justify-between gap-2">
        <p class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">{@label}</p>
        
        <span
          :if={@delta}
          class={[
            "inline-flex items-center gap-0.5 rounded px-1.5 text-2xs font-medium tabular-nums",
            elem(@delta, 0) == :up && "bg-chart-3/10 text-foreground",
            elem(@delta, 0) == :down && "bg-destructive/10 text-destructive",
            elem(@delta, 0) == :flat && "bg-muted text-muted-foreground"
          ]}
          title="Against the previous period of the same length"
        >
          <.icon :if={elem(@delta, 0) == :up} name="hero-arrow-up-right" class="size-3" />
          <.icon :if={elem(@delta, 0) == :down} name="hero-arrow-down-right" class="size-3" /> {elem(
            @delta,
            1
          )}
        </span>
      </div>
      
      <p class="mt-1.5 text-xl font-semibold tabular-nums">{@value}</p>
      
      <p :if={@hint} class="mt-0.5 text-xs text-tertiary-foreground">{@hint}</p>
      
      <div :if={@inner_block != []} class="mt-3">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil
  attr :href, :string, default: nil
  attr :tone, :any, default: nil

  defp question(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@href}
      class={[
        "block rounded-lg border p-3 transition-colors",
        @href && "hover:bg-accent/50",
        @tone == :primary && "border-primary/40 bg-primary/5",
        @tone == :attention && "border-chart-4/50",
        @tone not in [:primary, :attention] && "border-border bg-card"
      ]}
    >
      <p class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">{@label}</p>
      
      <p class="mt-1 text-base font-semibold tabular-nums">{@value}</p>
      
      <p :if={@hint} class="text-xs text-tertiary-foreground">{@hint}</p>
    </.link>
    """
  end

  attr :title, :string, required: true
  attr :description, :string, default: nil
  slot :inner_block, required: true

  defp panel(assigns) do
    ~H"""
    <section class="rounded-lg border border-border bg-card p-4 sm:p-5">
      <header class="mb-4">
        <h2 class="text-sm font-medium">{@title}</h2>
        
        <p :if={@description} class="text-xs text-tertiary-foreground">{@description}</p>
      </header>
       {render_slot(@inner_block)}
    </section>
    """
  end

  defp period_label(%{range: :today, to: to}), do: "Trading on #{date(to)}"
  defp period_label(%{range: :fy, from: from, to: to}), do: "#{date(from)} – #{date(to)}"
  defp period_label(%{from: from, to: to}), do: "#{date(from)} – #{date(to)}"

  defp pluralise(1, word), do: word
  defp pluralise(_count, word), do: word <> "s"

  defp credited?(%{credited: credited}), do: Decimal.gt?(credited, 0)

  # Only mentions credits when there are some — an untouched period should not
  # be cluttered with "less ₹0.00 credited".
  defp revenue_hint(totals) do
    if credited?(totals) do
      "#{money(totals.gross_revenue)} billed less #{money(totals.credited)} credited"
    else
      "across #{totals.count} #{pluralise(totals.count, "invoice")}"
    end
  end

  defp gst_hint(gst) do
    if Decimal.gt?(gst.igst, 0),
      do:
        "#{money_short(Decimal.add(gst.cgst, gst.sgst))} intra · #{money_short(gst.igst)} inter-state",
      else: "all intra-state (CGST + SGST)"
  end

  defp average(%{count: 0}), do: "—"
  defp average(%{revenue: revenue, count: count}), do: money(Decimal.div(revenue, count))

  defp credit_rate(%{gross_revenue: gross, credited: credited}) do
    if Decimal.gt?(gross, 0) do
      "#{credited |> Decimal.div(gross) |> Decimal.mult(100) |> Decimal.round(1) |> Decimal.to_string(:normal)}%"
    else
      "0%"
    end
  end

  defp b2b_share(rows) do
    total = Enum.reduce(rows, Decimal.new(0), &Decimal.add(&2, Decimal.max(&1.net, 0)))
    b2b = Enum.find(rows, &String.starts_with?(&1.label, "B2B"))

    if b2b && Decimal.gt?(total, 0) do
      "#{b2b.net |> Decimal.max(0) |> Decimal.div(total) |> Decimal.mult(100) |> Decimal.round(0) |> Decimal.to_string(:normal)}%"
    else
      "0%"
    end
  end

  # {direction, "12.5%"} against the previous period, or nil when there is no
  # previous figure to compare with (a percentage of nothing means nothing).
  defp delta(current, previous) when is_integer(current),
    do: delta(Decimal.new(current), Decimal.new(previous))

  defp delta(%Decimal{} = current, %Decimal{} = previous) do
    if Decimal.eq?(previous, 0) do
      nil
    else
      change =
        current
        |> Decimal.sub(previous)
        |> Decimal.div(Decimal.abs(previous))
        |> Decimal.mult(100)
        |> Decimal.round(1)

      direction =
        cond do
          Decimal.gt?(change, 0) -> :up
          Decimal.lt?(change, 0) -> :down
          true -> :flat
        end

      {direction, "#{change |> Decimal.abs() |> Decimal.to_string(:normal)}%"}
    end
  end
end
