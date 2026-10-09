defmodule RealinvoiceCloudWeb.Gst.Gstr1Live do
  @moduledoc """
  GST reports: a period's outward supplies laid out as GSTR-1's tables, ready
  to hand to the CA. The period, desk and section all live in the URL, so a
  view can be bookmarked or sent to someone.

  The figures come from `RealinvoiceCloud.Gst.Gstr1`, whose moduledoc says which
  are stored and which are derived. This page shows the reconciliation between
  the two instead of hiding it.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_reports}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Gst.Gstr1

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Sales.subscribe()

    {:ok,
     socket
     |> assign(:page_title, "GST reports")
     |> assign(:nodes, Sales.list_store_nodes())
     |> assign(:sections, Gstr1.sections())}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    today = Date.utc_today()
    default_from = Date.beginning_of_month(today)

    from = parse_date(params["from"], default_from)
    to = parse_date(params["to"], today)
    {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}
    section = if Gstr1.section?(params["section"]), do: params["section"], else: "summary"
    node = params["node"] || ""

    {:noreply,
     socket
     |> assign(:today, today)
     |> assign(:filters, %{"from" => from, "to" => to, "node" => node})
     |> assign(:section, section)
     |> load()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply,
     push_patch(socket, to: report_path(socket.assigns, Map.take(params, ~w(from to node))))}
  end

  # A sale or a credit note anywhere changes the return; redraw it.
  @impl true
  def handle_info({_event, _record}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{"from" => from, "to" => to, "node" => node} = socket.assigns.filters
    report = Gstr1.gstr1(from, to, node: node)

    socket
    |> assign(:report, report)
    |> assign(:table, Gstr1.table(report, socket.assigns.section))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:gst}
      title="GST reports"
      subtitle={"GSTR-1 working papers · #{date(@filters["from"])} – #{date(@filters["to"])}"}
    >
      <:actions>
        <.link
          id="report-csv"
          href={~p"/gst/gstr1.csv?#{csv_params(@filters, @section)}"}
          class="hidden sm:block"
        >
          <.button size="sm" variant="outline">
            <.icon name="hero-arrow-down-tray" class="mr-1.5 size-4" /> Export CSV
          </.button>
        </.link>
      </:actions>
      
      <div class="space-y-5">
        <div class="flex flex-wrap items-end justify-between gap-3">
          <form
            id="report-filters"
            phx-change="filter"
            phx-submit="filter"
            class="flex flex-wrap items-end gap-3"
          >
            <div class="space-y-1.5">
              <.label for="report-from">From</.label>
              
              <.input
                id="report-from"
                type="date"
                name="from"
                value={Date.to_iso8601(@filters["from"])}
              />
            </div>
            
            <div class="space-y-1.5">
              <.label for="report-to">To</.label>
               <.input id="report-to" type="date" name="to" value={Date.to_iso8601(@filters["to"])} />
            </div>
            
            <div class="space-y-1.5">
              <.label for="report-node">Desk</.label>
              
              <.select_input id="report-node" name="node" value={@filters["node"]} prompt="All desks">
                <option :for={node <- @nodes} value={node} selected={@filters["node"] == node}>
                  {node}
                </option>
              </.select_input>
            </div>
          </form>
          
          <div id="report-presets" class="flex flex-wrap gap-1.5">
            <.link
              :for={{label, from, to} <- presets(@today)}
              patch={
                report_path(assigns, %{"from" => Date.to_iso8601(from), "to" => Date.to_iso8601(to)})
              }
              class={[
                "rounded-md border border-border px-2.5 py-1 text-xs transition-colors hover:bg-accent",
                @filters["from"] == from && @filters["to"] == to &&
                  "bg-accent font-medium text-accent-foreground"
              ]}
            >
              {label}
            </.link>
          </div>
        </div>
        
        <div class="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          <.figure label="Documents" value={"#{@report.invoice_count} invoices"}>
            {@report.credit_note_count} credit {if @report.credit_note_count == 1,
              do: "note",
              else: "notes"}
          </.figure>
          
          <.figure label="Taxable value (net)" value={money(total(@report.summary, :taxable))}>
            after credit notes
          </.figure>
          
          <.figure label="Output tax (net)" value={money(total(@report.summary, :tax))}>
            CGST {money_short(total(@report.summary, :cgst))} · SGST {money_short(
              total(@report.summary, :sgst)
            )} · IGST {money_short(total(@report.summary, :igst))}
          </.figure>
          
          <.figure label="Line-level tax check" value={reconciliation_label(@report.reconciliation)}>
            stored invoice tax against tax derived from lines
          </.figure>
        </div>
        
        <div
          :if={@report.missing_hsn != []}
          id="missing-hsn"
          class="flex gap-3 rounded-lg border border-chart-4/40 bg-chart-4/10 p-3 text-sm"
        >
          <.icon name="hero-exclamation-triangle" class="mt-0.5 size-4 shrink-0" />
          <div>
            <p class="font-medium">
              {length(@report.missing_hsn)} billed {if length(@report.missing_hsn) == 1,
                do: "line has",
                else: "lines have"} no HSN/SAC code
            </p>
            
            <p class="text-muted-foreground">
              Rule 46 requires one on every tax invoice and table 12 cannot be filed without it. First few: {@report.missing_hsn
              |> Enum.take(4)
              |> Enum.map_join("; ", &"#{&1.invoice_no} (#{&1.desk}) — #{&1.item}")}.
              Add the code on the item in <.link navigate={~p"/items"} class="underline">Items</.link>.
            </p>
          </div>
        </div>
        
        <nav
          id="report-sections"
          aria-label="Report sections"
          class="-mx-1 flex gap-1 overflow-x-auto border-b border-border px-1"
        >
          <.link
            :for={{key, label} <- @sections}
            id={"section-#{key}"}
            patch={report_path(assigns, %{"section" => key})}
            data-active={to_string(@section == key)}
            class={[
              "-mb-px shrink-0 border-b-2 border-transparent px-3 py-2 text-sm whitespace-nowrap",
              "text-muted-foreground transition-colors hover:text-foreground",
              "data-[active=true]:border-primary data-[active=true]:font-medium data-[active=true]:text-foreground"
            ]}
          >
            {label}
            <span class="ml-1 text-xs text-tertiary-foreground">{section_count(@report, key)}</span>
          </.link>
        </nav>
        
        <p class="text-xs text-tertiary-foreground">{section_note(@section)}</p>
        
        <div :if={@table.rows != []} class="overflow-x-auto rounded-lg border border-border">
          <.table id={"report-table-#{@section}"}>
            <.table_header>
              <.table_row>
                <.table_head
                  :for={{label, kind} <- @table.columns}
                  class={
                    if(numeric?(kind),
                      do: "text-right font-normal text-tertiary-foreground",
                      else: "font-normal text-tertiary-foreground"
                    )
                  }
                >
                  {label}
                </.table_head>
              </.table_row>
            </.table_header>
            
            <.table_body>
              <.table_row :for={row <- @table.rows}>
                <.table_cell
                  :for={{value, {_label, kind}} <- Enum.zip(row, @table.columns)}
                  class={
                    if(numeric?(kind), do: "text-right whitespace-nowrap tabular-nums", else: nil)
                  }
                >
                  {cell(value, kind)}
                </.table_cell>
              </.table_row>
              
              <.table_row :if={totals_row?(@table)} class="bg-muted/40 font-medium">
                <.table_cell
                  :for={{{_label, kind}, index} <- Enum.with_index(@table.columns)}
                  class={
                    if(numeric?(kind), do: "text-right whitespace-nowrap tabular-nums", else: nil)
                  }
                >
                  {column_total(@table, index, kind)}
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>
        
        <.empty_state
          :if={@table.rows == []}
          icon="hero-document-chart-bar"
          title="Nothing to report"
          message="No document in this period falls into this table."
        />
        <p class="text-xs text-tertiary-foreground">
          These are working papers for your GST practitioner, not a filed return. E-invoicing (IRN and
          QR code) and e-way bills need your GSTN / NIC API credentials and are mandatory only above the
          notified turnover; they are not generated here.
        </p>
      </div>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  slot :inner_block

  defp figure(assigns) do
    ~H"""
    <div class="rounded-lg border border-border bg-card p-4">
      <p class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">{@label}</p>
      
      <p class="mt-1.5 text-base font-semibold tabular-nums">{@value}</p>
      
      <p class="mt-0.5 text-xs text-tertiary-foreground">{render_slot(@inner_block)}</p>
    </div>
    """
  end

  defp presets(today) do
    month = Date.beginning_of_month(today)
    last_month_end = Date.add(month, -1)
    quarter_start = Date.new!(today.year, div(today.month - 1, 3) * 3 + 1, 1)

    [
      {"This month", month, today},
      {"Last month", Date.beginning_of_month(last_month_end), last_month_end},
      {"This quarter", quarter_start, today},
      {FinancialYear.name(today), FinancialYear.start_of(today), today}
    ]
  end

  defp report_path(assigns, changes) do
    params =
      %{
        "from" => Date.to_iso8601(assigns.filters["from"]),
        "to" => Date.to_iso8601(assigns.filters["to"]),
        "node" => assigns.filters["node"],
        "section" => assigns.section
      }
      |> Map.merge(changes)
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

    ~p"/gst/gstr1?#{params}"
  end

  defp csv_params(filters, section) do
    [
      section: section,
      from: Date.to_iso8601(filters["from"]),
      to: Date.to_iso8601(filters["to"]),
      node: filters["node"]
    ]
    |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
  end

  defp parse_date(value, default) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> default
    end
  end

  defp parse_date(_value, default), do: default

  defp section_count(report, "summary"), do: length(report.summary)
  defp section_count(report, "hsn"), do: length(report.hsn)
  defp section_count(report, "docs"), do: length(report.docs)

  defp section_count(report, key),
    do: report |> Map.fetch!(String.to_existing_atom(key)) |> length()

  defp section_note("summary"),
    do:
      "Month by month, from the stored invoice and credit-note totals. Credit notes reduce the month they are dated in."

  defp section_note("b2b"),
    do: "Table 4A — invoices to registered buyers, one row per invoice per tax rate."

  defp section_note("b2cl"),
    do:
      "Table 5 — inter-state invoices to unregistered buyers above #{money(Gstr1.b2cl_threshold())}, one row per invoice per rate."

  defp section_note("b2cs"),
    do:
      "Table 7 — all other sales to unregistered buyers, consolidated by place of supply and rate."

  defp section_note("cdnr"),
    do: "Table 9B — credit notes against invoices to registered buyers, at their stored totals."

  defp section_note("cdnur"),
    do: "Table 9B — credit notes against invoices to unregistered buyers, at their stored totals."

  defp section_note("hsn"),
    do: "Table 12 — by HSN/SAC, unit and rate, reported separately for B2B and B2C supplies."

  defp section_note("docs"),
    do: "Table 13 — the range of document numbers issued in the period, per desk series."

  defp numeric?(kind), do: kind in [:money, :number, :rate]

  defp cell(nil, _kind), do: "—"
  defp cell(%Decimal{} = value, :money), do: money(value)
  defp cell(%Decimal{} = value, :rate), do: percent(value)
  defp cell(%Decimal{} = value, :number), do: qty(value)
  defp cell(%Date{} = value, :date), do: date(value)
  defp cell(value, _kind), do: to_string(value)

  defp totals_row?(%{rows: rows, columns: columns}),
    do: length(rows) > 1 and Enum.any?(columns, fn {_l, kind} -> kind == :money end)

  defp column_total(%{rows: rows}, 0, _kind), do: "Total (#{length(rows)})"

  defp column_total(%{rows: rows}, index, :money) do
    rows
    |> Enum.map(&Enum.at(&1, index))
    |> Enum.reduce(Decimal.new("0.00"), &Decimal.add(&2, &1))
    |> money()
  end

  defp column_total(_table, _index, _kind), do: ""

  defp total(rows, field),
    do: Enum.reduce(rows, Decimal.new("0.00"), &Decimal.add(&2, Map.fetch!(&1, field)))

  defp reconciliation_label(%{difference: difference}) do
    if Decimal.eq?(difference, 0),
      do: "Ties out",
      else: "Off by #{money(Decimal.abs(difference))}"
  end
end
