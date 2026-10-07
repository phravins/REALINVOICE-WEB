defmodule RealinvoiceCloud.Purchases.Payables do
  @moduledoc """
  Whom we have to pay: every open purchase bill with something still owing,
  aged by its due date (its own, else the bill date plus the vendor's payment
  terms).
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Analytics.Ageing
  alias RealinvoiceCloud.Purchases

  @doc """
  Open bills as of `as_of`, oldest due first, each with `:bill`, `:vendor`,
  `:due`, `:outstanding`, `:days_overdue` and `:bucket`.
  """
  def open_items(as_of \\ Date.utc_today(), filters \\ %{}) do
    filters
    |> Map.put(:status, "open")
    |> Map.put(:to, as_of)
    |> Purchases.list_bills()
    |> Enum.map(fn bill ->
      due = bill.due_date || Date.add(bill.bill_date, bill.vendor.payment_terms_days || 0)
      {days, bucket} = Ageing.classify(due, as_of)

      %{
        bill: bill,
        vendor: bill.vendor,
        due: due,
        outstanding: Purchases.bill_outstanding(bill),
        days_overdue: days,
        bucket: bucket
      }
    end)
    |> Enum.filter(&Decimal.gt?(&1.outstanding, 0))
    |> Enum.sort_by(& &1.due, Date)
  end

  @doc "Totals per vendor, largest first, each with its ageing buckets."
  def by_vendor(rows) do
    rows
    |> Enum.group_by(& &1.vendor.id)
    |> Enum.map(fn {_id, items} ->
      %{vendor: hd(items).vendor, count: length(items), ageing: Ageing.totals(items)}
    end)
    |> Enum.sort_by(& &1.ageing.total, {:desc, Decimal})
  end
end
