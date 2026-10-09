defmodule RealinvoiceCloudWeb.Gst.GstLive do
  @moduledoc """
  GST visibility: GST on sales against GST on purchases, month by month, and
  the approximate amount payable — with the way into the GSTR-1 working papers.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_reports}}

  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Gst.Position

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, :page_title, "GST")}

  @impl true
  def handle_params(params, _uri, socket) do
    today = Date.utc_today()
    from = parse(params["from"]) || FinancialYear.start_of(today)
    to = parse(params["to"]) || today

    {:noreply,
     socket
     |> assign(from: from, to: to, today: today)
     |> assign(:position, Position.monthly(from, to))
     |> assign(:locked_until, Company.books_locked_until())}
  end

  @impl true
  def handle_event("period", %{"from" => from, "to" => to}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/gst?#{[from: from, to: to]}")}

  defp parse(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp parse(_), do: nil

  defp month_label("Total"), do: "Total"

  defp month_label(month) do
    [y, m] = String.split(month, "-")
    Calendar.strftime(Date.new!(String.to_integer(y), String.to_integer(m), 1), "%b %Y")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:gst}
      title="GST"
      subtitle="An estimate of your GST position — not a return"
    >
      <:actions>
        <.link navigate={~p"/gst/gstr1"}>
          <.button size="sm" variant="outline">GSTR-1 working papers</.button>
        </.link>
      </:actions>
      
      <div class="space-y-6">
        <form id="gst-period" phx-change="period" class="flex flex-wrap items-end gap-3">
          <div class="space-y-1.5">
            <.label for="gst-from">From</.label><.input
              id="gst-from"
              type="date"
              name="from"
              value={Date.to_iso8601(@from)}
            />
          </div>
          
          <div class="space-y-1.5">
            <.label for="gst-to">To</.label><.input
              id="gst-to"
              type="date"
              name="to"
              value={Date.to_iso8601(@to)}
            />
          </div>
        </form>
        
        <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          <div class="rounded-lg border border-border p-4">
            <p class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">
              GST on sales
            </p>
            
            <p id="gst-output" class="mt-1 text-xl font-semibold tabular-nums">
              {money(@position.total.output.total)}
            </p>
            
            <p class="text-xs text-tertiary-foreground">after credit notes</p>
          </div>
          
          <div class="rounded-lg border border-border p-4">
            <p class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">
              GST on purchases
            </p>
            
            <p id="gst-input" class="mt-1 text-xl font-semibold tabular-nums">
              {money(@position.total.input.total)}
            </p>
            
            <p class="text-xs text-tertiary-foreground">claimable input credit</p>
          </div>
          
          <div class="rounded-lg border border-border p-4">
            <p class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">
              Reverse charge
            </p>
            
            <p class="mt-1 text-xl font-semibold tabular-nums">{money(@position.total.rcm.total)}</p>
            
            <p class="text-xs text-tertiary-foreground">payable in cash, then claimed</p>
          </div>
          
          <div class="rounded-lg border border-primary/40 bg-primary/5 p-4">
            <p class="text-2xs font-semibold uppercase tracking-wider text-faint-foreground">
              Approximate GST payable
            </p>
            
            <p
              id="gst-payable"
              class={[
                "mt-1 text-xl font-semibold tabular-nums",
                Decimal.negative?(@position.total.payable) && "text-chart-3"
              ]}
            >
              {money(@position.total.payable)}
            </p>
            
            <p class="text-xs text-tertiary-foreground">
              {if Decimal.negative?(@position.total.payable),
                do: "more credit than liability",
                else: "sales + reverse charge − credit"}
            </p>
          </div>
        </div>
        
        <.record_table
          id="gst-months"
          rows={@position.rows ++ [@position.total]}
          row_class={&if(&1.month == "Total", do: "bg-muted/40 font-medium")}
        >
          <:col :let={r} label="Month">{month_label(r.month)}</:col>
          
          <:col :let={r} label="CGST on sales" align="right">{money(r.output.cgst)}</:col>
          
          <:col :let={r} label="SGST on sales" align="right">{money(r.output.sgst)}</:col>
          
          <:col :let={r} label="IGST on sales" align="right">{money(r.output.igst)}</:col>
          
          <:col :let={r} label="Reverse charge" align="right">{money(r.rcm.total)}</:col>
          
          <:col :let={r} label="Input credit" align="right">{money(r.input.total)}</:col>
          
          <:col :let={r} label="Approx payable" align="right">
            <span class="font-medium">{money(r.payable)}</span>
          </:col>
        </.record_table>
        
        <p class="text-xs text-tertiary-foreground">
          Estimated from stored invoice, credit-note and purchase-bill figures. It does not know your GSTR-2B
          matching, credit carried forward, or interest — confirm with your accountant before paying. {if @locked_until,
            do: "Books are locked up to #{date(@locked_until)}."}
        </p>
      </div>
    </Layouts.app>
    """
  end
end
