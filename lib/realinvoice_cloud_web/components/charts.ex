defmodule RealinvoiceCloudWeb.Charts do
  @moduledoc """
  Server-rendered charts for the back office.

  Plain HTML and SVG, no charting library: LiveView re-renders them on every
  broadcast, so a chart stays live for free, and they print and theme like
  everything else on the page.

  Conventions every component here follows:

    * **Colour is a token, assigned in fixed order** — `series_bg/1` maps a series
      index to `--chart-1..5` and never cycles. A row keeps its colour when
      others are filtered away because callers pass the slot, not the rank.
    * **Values are always printed** beside the mark, in text tokens, so colour
      never carries meaning alone and the lighter slots need no contrast relief.
    * **Marks are thin with 4px rounded data-ends**, separated by a 2px gap.
    * **Every mark has a hover read-out** — a tooltip on columns, a `<title>`
      on SVG arcs — with a hit target at least as big as the mark.
    * Geometry is computed in floats; every figure shown to a reader is
      formatted from the original `Decimal`.
  """
  use Phoenix.Component

  import RealinvoiceCloudWeb.Format

  # Literal class names, so Tailwind's scanner sees every one of them.
  @bg {"bg-chart-1", "bg-chart-2", "bg-chart-3", "bg-chart-4", "bg-chart-5"}
  @stroke {"stroke-chart-1", "stroke-chart-2", "stroke-chart-3", "stroke-chart-4",
           "stroke-chart-5"}

  @doc """
  The background class for categorical slot `n` (1-based). Beyond five, the
  series belongs in "Other" — callers fold it there; this never invents a hue.
  """
  def series_bg(n) when n in 1..5, do: elem(@bg, n - 1)
  def series_bg(_n), do: "bg-muted-foreground/40"

  defp stroke_slot(n) when n in 1..5, do: elem(@stroke, n - 1)
  defp stroke_slot(_n), do: "stroke-muted-foreground"

  ## Column chart — one column per day

  @doc """
  Daily columns: net revenue solid, the gross billed as a ghost column behind
  it, so a day with credits shows how much came off. Hover any day for the
  figures.

  `points` are maps with `:date`, `:net`, `:gross`, `:credited`, `:count`.
  """
  attr :id, :string, required: true
  attr :points, :list, required: true
  attr :height, :integer, default: 200

  def column_chart(assigns) do
    max =
      assigns.points
      |> Enum.map(&max(to_f(&1.gross), to_f(&1.net)))
      |> Enum.max(fn -> 0.0 end)

    {axis_max, ticks} = nice_ticks(max)
    every = max(1, ceil(length(assigns.points) / 8))

    assigns =
      assigns
      |> assign(:axis_max, axis_max)
      |> assign(:ticks, ticks)
      |> assign(:label_every, every)
      |> assign(:count, length(assigns.points))

    ~H"""
    <div id={@id} class="w-full" role="img" aria-label="Daily net revenue">
      <div class="flex gap-2">
        <%!-- y axis --%>
        <div
          class="relative w-12 shrink-0 text-right text-2xs text-faint-foreground tabular-nums"
          style={"height: #{@height}px"}
        >
          <span
            :for={tick <- @ticks}
            class="absolute right-0 -translate-y-1/2"
            style={"bottom: #{pct(tick, @axis_max)}%"}
          >
            {money_short(tick)}
          </span>
        </div>
        
        <div class="relative min-w-0 flex-1" style={"height: #{@height}px"}>
          <%!-- recessive grid --%>
          <div
            :for={tick <- @ticks}
            class={[
              "absolute inset-x-0 border-t",
              if(tick == 0, do: "border-border", else: "border-border/50 border-dashed")
            ]}
            style={"bottom: #{pct(tick, @axis_max)}%"}
          />
          <div class="chart-marks absolute inset-0 flex items-end gap-[2px]">
            <div
              :for={point <- @points}
              class="chart-mark group relative flex h-full min-w-0 flex-1 items-end justify-center"
            >
              <%!-- ghost: what was billed before credits --%>
              <div
                :if={positive?(point.credited)}
                class="absolute bottom-0 left-1/2 w-full max-w-7 -translate-x-1/2 rounded-t-[4px] bg-chart-1/20"
                style={"height: #{pct(to_f(point.gross), @axis_max)}%"}
              />
              <div
                class="relative w-full max-w-7 rounded-t-[4px] bg-chart-1"
                style={"height: #{pct(max(to_f(point.net), 0.0), @axis_max)}%"}
              /> <%!-- tooltip --%>
              <div class={[
                "pointer-events-none absolute bottom-full z-10 mb-1 hidden w-max rounded-md border border-border",
                "bg-popover px-2.5 py-1.5 text-xs text-popover-foreground shadow-md group-hover:block",
                tooltip_side(point, @points)
              ]}>
                <p class="font-medium">{date(point.date)}</p>
                
                <p class="tabular-nums">Net {money(point.net)}</p>
                
                <p :if={positive?(point.credited)} class="text-muted-foreground tabular-nums">
                  Billed {money(point.gross)} · credited {money(point.credited)}
                </p>
                
                <p class="text-muted-foreground">
                  {point.count} {if point.count == 1, do: "invoice", else: "invoices"}
                </p>
              </div>
            </div>
          </div>
        </div>
      </div>
       <%!-- x axis --%>
      <div class="ml-14 mt-1.5 flex gap-[2px] text-2xs text-faint-foreground">
        <span
          :for={{point, index} <- Enum.with_index(@points)}
          class="min-w-0 flex-1 overflow-visible text-center whitespace-nowrap"
        >
          {if rem(@count - 1 - index, @label_every) == 0,
            do: Calendar.strftime(point.date, "%d %b"),
            else: ""}
        </span>
      </div>
    </div>
    """
  end

  # Keep the tooltip inside the plot: the last few columns open leftwards.
  defp tooltip_side(point, points) do
    index = Enum.find_index(points, &(&1 == point)) || 0
    count = length(points)

    cond do
      index >= count - 3 -> "right-0"
      index < 3 -> "left-0"
      true -> "left-1/2 -translate-x-1/2"
    end
  end

  ## Sparkline

  @doc """
  A 2px trend line for a stat tile. Shape only — the tile carries the number.
  """
  attr :values, :list, required: true
  attr :class, :string, default: "h-8 w-full"

  def sparkline(assigns) do
    values = Enum.map(assigns.values, &to_f/1)
    {lo, hi} = Enum.min_max(values, fn -> {0.0, 0.0} end)
    span = if hi == lo, do: 1.0, else: hi - lo
    last = max(length(values) - 1, 1)

    points =
      values
      |> Enum.with_index()
      |> Enum.map_join(" ", fn {v, i} ->
        x = i / last * 100
        y = 28 - (v - lo) / span * 26
        "#{Float.round(x * 1.0, 2)},#{Float.round(y * 1.0, 2)}"
      end)

    assigns = assign(assigns, :points, points)

    ~H"""
    <svg viewBox="0 0 100 30" preserveAspectRatio="none" class={@class} aria-hidden="true">
      <polyline
        points={@points}
        fill="none"
        class="stroke-chart-1"
        stroke-width="2"
        stroke-linecap="round"
        stroke-linejoin="round"
        vector-effect="non-scaling-stroke"
      />
    </svg>
    """
  end

  ## Donut

  @doc """
  A part-to-whole ring with its legend. `rows` are maps with `:label` and a
  `Decimal` `:net`; anything past the fourth is folded into "Other" so no
  colour is ever invented. Negative values (a refund-only slice) are drawn as
  zero but still listed.
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :center_label, :string, default: nil
  attr :center_value, :string, default: nil

  def donut(assigns) do
    rows = fold_other(assigns.rows, 4)
    total = rows |> Enum.map(&max(to_f(&1.net), 0.0)) |> Enum.sum()
    circumference = 100.0
    # A 2px-equivalent surface gap between arcs, only when there is more than one.
    gap = if Enum.count(rows, &(to_f(&1.net) > 0)) > 1, do: 1.2, else: 0.0

    {arcs, _offset} =
      rows
      |> Enum.with_index(1)
      |> Enum.map_reduce(0.0, fn {row, slot}, offset ->
        share = if total > 0, do: max(to_f(row.net), 0.0) / total * circumference, else: 0.0
        length = max(share - gap, 0.0)

        {%{row: row, slot: slot, length: length, offset: offset, share: share}, offset + share}
      end)

    assigns = assign(assigns, arcs: arcs, total: total)

    ~H"""
    <div id={@id} class="flex flex-col items-center gap-5 sm:flex-row sm:items-center">
      <div class="relative size-36 shrink-0">
        <svg viewBox="0 0 42 42" class="size-full -rotate-90">
          <circle cx="21" cy="21" r="15.9155" fill="none" class="stroke-muted" stroke-width="5" />
          <circle
            :for={arc <- @arcs}
            :if={arc.length > 0}
            cx="21"
            cy="21"
            r="15.9155"
            fill="none"
            class={["chart-mark", stroke_slot(arc.slot)]}
            stroke-width="5"
            stroke-dasharray={"#{fmt(arc.length)} #{fmt(100 - arc.length)}"}
            stroke-dashoffset={fmt(-arc.offset)}
          >
            <title>{arc.row.label}: {money(arc.row.net)} ({share_label(arc.share)})</title>
          </circle>
        </svg>
        
        <div class="absolute inset-0 flex flex-col items-center justify-center text-center">
          <span :if={@center_value} class="text-sm font-semibold tabular-nums">{@center_value}</span>
          <span :if={@center_label} class="text-2xs text-tertiary-foreground">{@center_label}</span>
        </div>
      </div>
      
      <ul class="w-full min-w-0 flex-1 space-y-1.5 text-sm">
        <li :for={arc <- @arcs} class="flex items-center gap-2">
          <span class={["size-2.5 shrink-0 rounded-[3px]", series_bg(arc.slot)]} />
          <span class="min-w-0 flex-1 truncate">{arc.row.label}</span>
          <span class="tabular-nums text-muted-foreground">{share_label(arc.share)}</span>
          <span class="w-24 text-right font-medium tabular-nums">{money_short(arc.row.net)}</span>
        </li>
        
        <li :if={@arcs == []} class="text-muted-foreground">Nothing billed in this period.</li>
      </ul>
    </div>
    """
  end

  defp fold_other(rows, keep) when length(rows) <= keep + 1, do: rows

  defp fold_other(rows, keep) do
    {head, tail} = Enum.split(rows, keep)

    other =
      Enum.reduce(tail, %{label: "Other", net: Decimal.new(0)}, fn row, acc ->
        %{acc | net: Decimal.add(acc.net, row.net)}
      end)

    head ++ [other]
  end

  defp share_label(share), do: "#{round(share)}%"

  ## Stacked bar

  @doc """
  One horizontal bar split into parts, with a legend underneath — for a total
  made of a few named components (CGST / SGST / IGST). `parts` are
  `{label, Decimal}` tuples, in slot order.
  """
  attr :id, :string, required: true
  attr :parts, :list, required: true

  def stacked_bar(assigns) do
    total = assigns.parts |> Enum.map(fn {_l, v} -> max(to_f(v), 0.0) end) |> Enum.sum()
    assigns = assign(assigns, :total, total)

    ~H"""
    <div id={@id} class="space-y-3">
      <div class="chart-marks flex h-3 w-full gap-[2px] overflow-hidden rounded-[4px] bg-muted">
        <div
          :for={{{label, value}, n} <- Enum.with_index(@parts, 1)}
          :if={to_f(value) > 0}
          class={["chart-mark h-full first:rounded-l-[4px] last:rounded-r-[4px]", series_bg(n)]}
          style={"width: #{pct(to_f(value), @total)}%"}
          title={"#{label}: #{money(value)}"}
        />
      </div>
      
      <ul class="grid gap-1.5 text-sm sm:grid-cols-3">
        <li :for={{{label, value}, n} <- Enum.with_index(@parts, 1)} class="flex items-center gap-2">
          <span class={["size-2.5 shrink-0 rounded-[3px]", series_bg(n)]} />
          <span class="text-muted-foreground">{label}</span>
          <span class="ml-auto font-medium tabular-nums sm:ml-1">{money(value)}</span>
        </li>
      </ul>
    </div>
    """
  end

  ## Horizontal bar list

  @doc """
  A ranked list with a thin bar under each row — desks, customers, items.
  Every row is one series, so all bars share slot 1: here the bar length is
  the message, not the colour. `rows` need `:label` and a `Decimal` `:net`;
  an optional `:href` makes the label a link and `:meta` adds a caption.
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :empty, :string, default: "Nothing in this period."

  def hbar_list(assigns) do
    max = assigns.rows |> Enum.map(&max(to_f(&1.net), 0.0)) |> Enum.max(fn -> 0.0 end)
    assigns = assign(assigns, :max, max)

    ~H"""
    <ul id={@id} class="space-y-3">
      <li :for={row <- @rows} class="space-y-1">
        <div class="flex items-baseline justify-between gap-3 text-sm">
          <span class="min-w-0 truncate">
            <.link :if={row[:href]} navigate={row.href} class="hover:underline">{row.label}</.link>
            <span :if={!row[:href]}>{row.label}</span>
            <span :if={row[:meta]} class="ml-1.5 text-xs text-tertiary-foreground">{row.meta}</span>
          </span>
           <span class="shrink-0 font-medium tabular-nums">{money(row.net)}</span>
        </div>
        
        <div class="h-1.5 w-full overflow-hidden rounded-full bg-muted">
          <div
            class="h-full rounded-full bg-chart-1"
            style={"width: #{pct(max(to_f(row.net), 0.0), @max)}%"}
          />
        </div>
      </li>
      
      <li :if={@rows == []} class="text-sm text-muted-foreground">{@empty}</li>
    </ul>
    """
  end

  ## Geometry helpers

  # A "nice" axis: round step (1, 2, 2.5, 5 × 10^n), four intervals.
  defp nice_ticks(max) when max <= 0, do: {1.0, [0.0]}

  defp nice_ticks(max) do
    raw = max / 4
    magnitude = :math.pow(10, Float.floor(:math.log10(raw)))
    normalised = raw / magnitude

    step =
      cond do
        normalised <= 1 -> 1
        normalised <= 2 -> 2
        normalised <= 2.5 -> 2.5
        normalised <= 5 -> 5
        true -> 10
      end * magnitude

    axis_max = Float.ceil(max / step) * step
    {axis_max, for(i <- 0..round(axis_max / step), do: i * step)}
  end

  defp pct(_value, total) when total <= 0, do: 0
  defp pct(value, total), do: Float.round(min(value / total, 1.0) * 100, 2)

  defp fmt(value), do: :erlang.float_to_binary(value * 1.0, decimals: 3)

  defp to_f(nil), do: 0.0
  defp to_f(%Decimal{} = d), do: Decimal.to_float(d)
  defp to_f(n) when is_integer(n), do: n * 1.0
  defp to_f(n) when is_float(n), do: n

  defp positive?(%Decimal{} = d), do: Decimal.gt?(d, 0)
  defp positive?(_), do: false
end
