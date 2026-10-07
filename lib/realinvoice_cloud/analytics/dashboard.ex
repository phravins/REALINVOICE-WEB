defmodule RealinvoiceCloud.Analytics.Dashboard do
  @moduledoc """
  The figures behind the dashboard.

  Every revenue figure is **net of credit notes**, each credit counted on its
  own date, with the gross and credited parts alongside so the netting is
  visible. Nothing here writes.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales.CreditNote
  alias RealinvoiceCloud.Sales.CreditNoteLine
  alias RealinvoiceCloud.Sales.Customer
  alias RealinvoiceCloud.Sales.Invoice
  alias RealinvoiceCloud.Sales.InvoiceLine

  @doc """
  The headline numbers for the dashboard, as of `date` (defaults to today).

  Revenue is **net of credit notes**. Each figure carries its gross and credited
  parts too, so a screen can show what was billed and what was given back rather
  than only the difference.

  A credit note counts against its own date, not its original invoice's: it
  reduces the day it was issued, which is how the desk's books treat it and what
  keeps last month's reported takings from changing after the fact.
  """
  def metrics(date \\ Date.utc_today()) do
    month_start = Date.beginning_of_month(date)

    %{
      date: date,
      today: totals_between(date, date),
      month: totals_between(month_start, date),
      by_node: revenue_by_node(date),
      last_invoice_at: last_invoice_date()
    }
  end

  @ranges [:today, :d7, :d30, :d90, :fy]

  @doc """
  The periods the dashboard can be viewed over.
  """
  def ranges, do: @ranges

  @doc """
  The first and last day of a dashboard period ending `today`.

  `:fy` runs from 1 April — the Indian financial year — not 1 January.
  """
  def period(range, today \\ Date.utc_today())
  def period(:today, today), do: {today, today}
  def period(:d7, today), do: {Date.add(today, -6), today}
  def period(:d30, today), do: {Date.add(today, -29), today}
  def period(:d90, today), do: {Date.add(today, -89), today}
  def period(:fy, today), do: {FinancialYear.start_of(today), today}

  @doc """
  Everything the analytics dashboard draws, for one period.

  Every revenue figure is **net of credit notes**, each credit counted on its
  own date (see `dashboard_metrics/1`), with the gross and credited parts kept
  alongside. The previous period of the same length comes back too, so the
  page can say whether things are up or down.

  The daily series covers at least the last 14 days even when the period is a
  single day, so "Today" still has a trend to sit against.
  """
  def analytics(range \\ :d30, today \\ Date.utc_today())
      when range in @ranges do
    {from, to} = period(range, today)
    days = Date.diff(to, from) + 1
    previous_to = Date.add(from, -1)
    previous_from = Date.add(from, -days)
    series_from = Enum.min([from, Date.add(to, -13)], Date)

    %{
      range: range,
      from: from,
      to: to,
      series: daily_series(series_from, to),
      totals: totals_between(from, to),
      previous: totals_between(previous_from, previous_to),
      by_node: revenue_by_node(from, to),
      by_payment: revenue_by_payment(from, to),
      gst: output_tax(from, to),
      registration: revenue_by_registration(from, to),
      top_customers: top_customers(from, to, 5),
      top_items: top_items(from, to, 5),
      last_invoice_at: last_invoice_date()
    }
  end

  # One entry per day, gaps filled with zero, so a quiet day is drawn as a
  # quiet day rather than silently skipped.
  defp daily_series(from, to) do
    billed =
      issued()
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> group_by([i], i.date)
      |> select([i], {i.date, %{gross: sum(i.grand_total), count: count(i.id)}})
      |> Repo.all()
      |> Map.new()

    credited =
      CreditNote
      |> where([c], c.date >= ^from and c.date <= ^to)
      |> group_by([c], c.date)
      |> select([c], {c.date, sum(c.grand_total)})
      |> Repo.all()
      |> Map.new()

    for date <- Date.range(from, to) do
      day = Map.get(billed, date, %{gross: nil, count: 0})
      gross = to_decimal(day.gross)
      given_back = to_decimal(Map.get(credited, date))

      %{
        date: date,
        gross: gross,
        credited: given_back,
        net: Decimal.sub(gross, given_back),
        count: day.count
      }
    end
  end

  # A credit is charged back to the payment mode of the invoice it corrects:
  # a refund on a card sale comes off card takings, not off "credit notes".
  defp revenue_by_payment(from, to) do
    billed =
      issued()
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> group_by([i], i.payment_type)
      |> select([i], {i.payment_type, %{gross: sum(i.grand_total), count: count(i.id)}})
      |> Repo.all()
      |> Map.new()

    credited =
      CreditNote
      |> join(:inner, [c], i in assoc(c, :original_invoice))
      |> where([c], c.date >= ^from and c.date <= ^to)
      |> group_by([_c, i], i.payment_type)
      |> select([c, i], {i.payment_type, sum(c.grand_total)})
      |> Repo.all()
      |> Map.new()

    net_rows(billed, credited, fn mode -> mode || "Unspecified" end)
  end

  # B2B (the customer has a GSTIN) against B2C (no GSTIN, or a counter sale) —
  # the split every GST return is organised around.
  defp revenue_by_registration(from, to) do
    billed =
      issued()
      |> join(:left, [i], c in assoc(i, :customer))
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> group_by([_i, c], fragment("coalesce(?, '') <> ''", c.gstin))
      |> select([i, c], {
        fragment("coalesce(?, '') <> ''", c.gstin),
        %{gross: sum(i.grand_total), count: count(i.id)}
      })
      |> Repo.all()
      |> Map.new()

    credited =
      CreditNote
      |> join(:inner, [c], i in assoc(c, :original_invoice))
      |> join(:left, [_c, i], cu in assoc(i, :customer))
      |> where([c], c.date >= ^from and c.date <= ^to)
      |> group_by([_c, _i, cu], fragment("coalesce(?, '') <> ''", cu.gstin))
      |> select([c, _i, cu], {fragment("coalesce(?, '') <> ''", cu.gstin), sum(c.grand_total)})
      |> Repo.all()
      |> Map.new()

    net_rows(billed, credited, fn
      true -> "B2B · registered"
      _ -> "B2C · unregistered"
    end)
  end

  defp net_rows(billed, credited, label) do
    billed
    |> Map.keys()
    |> Enum.concat(Map.keys(credited))
    |> Enum.uniq()
    |> Enum.map(fn key ->
      gross = to_decimal(get_in(billed, [key, :gross]))
      given_back = to_decimal(Map.get(credited, key))

      %{
        label: label.(key),
        gross: gross,
        credited: given_back,
        net: Decimal.sub(gross, given_back),
        count: get_in(billed, [key, :count]) || 0
      }
    end)
    |> Enum.sort_by(& &1.net, {:desc, Decimal})
  end

  # Output tax for the period: what invoices charged, less what credit notes
  # handed back. Stored figures only — nothing is recomputed.
  defp output_tax(from, to) do
    charged =
      issued()
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> select([i], %{cgst: sum(i.cgst), sgst: sum(i.sgst), igst: sum(i.igst)})
      |> Repo.one()

    reversed =
      CreditNote
      |> where([c], c.date >= ^from and c.date <= ^to)
      |> select([c], %{cgst: sum(c.cgst), sgst: sum(c.sgst), igst: sum(c.igst)})
      |> Repo.one()

    net =
      Map.new([:cgst, :sgst, :igst], fn key ->
        {key, Decimal.sub(to_decimal(charged[key]), to_decimal(reversed[key]))}
      end)

    Map.put(net, :total, net.cgst |> Decimal.add(net.sgst) |> Decimal.add(net.igst))
  end

  defp top_customers(from, to, limit) do
    billed =
      issued()
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> group_by([i], i.customer_id)
      |> select([i], {i.customer_id, %{gross: sum(i.grand_total), count: count(i.id)}})
      |> Repo.all()
      |> Map.new()

    credited =
      CreditNote
      |> join(:inner, [c], i in assoc(c, :original_invoice))
      |> where([c], c.date >= ^from and c.date <= ^to)
      |> group_by([_c, i], i.customer_id)
      |> select([c, i], {i.customer_id, sum(c.grand_total)})
      |> Repo.all()
      |> Map.new()

    rows =
      billed
      |> net_rows(credited, & &1)
      |> Enum.take(limit)

    ids = rows |> Enum.map(& &1.label) |> Enum.reject(&is_nil/1)

    names =
      Customer
      |> where([c], c.id in ^ids)
      |> select([c], {c.id, c.name})
      |> Repo.all()
      |> Map.new()

    Enum.map(rows, fn row ->
      row
      |> Map.put(:customer_id, row.label)
      |> Map.put(:label, Map.get(names, row.label, "Counter sale"))
    end)
  end

  # By taxable value (line totals, pre-tax), net of credited lines.
  defp top_items(from, to, limit) do
    billed =
      InvoiceLine
      |> join(:inner, [l], i in assoc(l, :invoice))
      |> where([_l, i], i.date >= ^from and i.date <= ^to and i.status == "issued")
      |> group_by([l], l.item_id)
      |> select([l], {l.item_id, %{gross: sum(l.line_total), count: count(l.id)}})
      |> Repo.all()
      |> Map.new()

    credited =
      CreditNoteLine
      |> join(:inner, [l], c in assoc(l, :credit_note))
      |> where([_l, c], c.date >= ^from and c.date <= ^to)
      |> group_by([l], l.item_id)
      |> select([l], {l.item_id, sum(l.line_total)})
      |> Repo.all()
      |> Map.new()

    rows =
      billed
      |> net_rows(credited, & &1)
      |> Enum.take(limit)

    item_ids = rows |> Enum.map(& &1.label) |> Enum.reject(&is_nil/1)

    items =
      Item
      |> where([i], i.id in ^item_ids)
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    Enum.map(rows, fn row ->
      item = Map.get(items, row.label)

      row
      |> Map.put(:item_id, row.label)
      |> Map.put(:label, (item && (item.description || item.item_code)) || "Unknown item")
      |> Map.put(:hsn_sac, item && item.hsn_sac)
    end)
  end

  defp totals_between(from, to) do
    gross =
      issued()
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> select([i], %{revenue: coalesce(sum(i.grand_total), 0), count: count(i.id)})
      |> Repo.one()

    credited =
      CreditNote
      |> where([c], c.date >= ^from and c.date <= ^to)
      |> select([c], %{credited: coalesce(sum(c.grand_total), 0), count: count(c.id)})
      |> Repo.one()

    gross_revenue = to_decimal(gross.revenue)
    credited_total = to_decimal(credited.credited)

    %{
      revenue: Decimal.sub(gross_revenue, credited_total),
      gross_revenue: gross_revenue,
      credited: credited_total,
      count: gross.count,
      credit_note_count: credited.count
    }
  end

  defp revenue_by_node(date), do: revenue_by_node(date, date)

  defp revenue_by_node(from, to) do
    gross =
      issued()
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> group_by([i], i.store_node_id)
      |> select([i], %{
        node: i.store_node_id,
        revenue: coalesce(sum(i.grand_total), 0),
        count: count(i.id)
      })
      |> Repo.all()
      |> Map.new(&{&1.node, &1})

    credited =
      CreditNote
      |> where([c], c.date >= ^from and c.date <= ^to)
      |> group_by([c], c.store_node_id)
      |> select([c], %{
        node: c.store_node_id,
        credited: coalesce(sum(c.grand_total), 0),
        count: count(c.id)
      })
      |> Repo.all()
      |> Map.new(&{&1.node, &1})

    # A desk that only issued credits today still belongs on the breakdown —
    # leaving it out would hide a refund-only day entirely.
    gross
    |> Map.keys()
    |> Enum.concat(Map.keys(credited))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn node ->
      billed = to_decimal(get_in(gross, [node, :revenue]))
      given_back = to_decimal(get_in(credited, [node, :credited]))

      %{
        node: node,
        revenue: Decimal.sub(billed, given_back),
        gross_revenue: billed,
        credited: given_back,
        count: get_in(gross, [node, :count]) || 0,
        credit_note_count: get_in(credited, [node, :count]) || 0
      }
    end)
  end

  defp last_invoice_date do
    issued()
    |> select([i], max(i.date))
    |> Repo.one()
  end

  @doc """
  The five questions the owner asks every day, for `from`..`to`:

    * **Money billed** — net sales (after credit notes)
    * **Money received** — sales paid at the counter plus customer receipts
    * **Money pending** — what customers owe today
    * **Bills received** / **vendors to pay** — purchases in the period, and
      what is owed to vendors today
    * **GST** — on sales, on purchases, and the approximate payable
  """
  def owner_summary(from, to, today \\ Date.utc_today()) do
    totals = totals_between(from, to)
    settled_at_sale = RealinvoiceCloud.Sales.Receipts.settled_at_sale()

    counter =
      issued()
      |> where([i], i.date >= ^from and i.date <= ^to and i.payment_type in ^settled_at_sale)
      |> select([i], coalesce(sum(i.grand_total), 0))
      |> Repo.one()
      |> to_decimal()

    receipts =
      RealinvoiceCloud.Sales.Receipt
      |> where([r], r.status == "active" and r.date >= ^from and r.date <= ^to)
      |> select([r], coalesce(sum(r.amount), 0))
      |> Repo.one()
      |> to_decimal()

    bills =
      RealinvoiceCloud.Purchases.PurchaseBill
      |> where([b], b.status == "open" and b.bill_date >= ^from and b.bill_date <= ^to)
      |> select([b], coalesce(sum(b.grand_total), 0))
      |> Repo.one()
      |> to_decimal()

    sum_outstanding =
      &Enum.reduce(&1, Decimal.new("0.00"), fn row, acc -> Decimal.add(acc, row.outstanding) end)

    gst = RealinvoiceCloud.Gst.Position.monthly(from, to).total

    %{
      billed: totals.revenue,
      received: Decimal.add(counter, receipts),
      pending: sum_outstanding.(RealinvoiceCloud.Sales.Receivables.open_items(today)),
      bills: bills,
      to_pay: sum_outstanding.(RealinvoiceCloud.Purchases.Payables.open_items(today)),
      gst_sales: gst.output.total,
      gst_purchases: gst.input.total,
      gst_payable: gst.payable
    }
  end

  # Cancelled invoices are void: they count towards no figure.
  defp issued, do: from(i in Invoice, where: i.status == "issued")

  defp to_decimal(nil), do: Decimal.new("0.00")
  defp to_decimal(%Decimal{} = value), do: value
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_float(value), do: Decimal.from_float(value)
end
