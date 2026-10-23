defmodule RealinvoiceCloud.Sales.Receivables do
  @moduledoc """
  Who has to pay us: every credit sale with something still owing, aged by its
  due date (the invoice's own, else its date plus the customer's credit days).
  Invoices paid at the counter and cancelled invoices are never receivable.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Analytics.Ageing
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Invoice
  alias RealinvoiceCloud.Sales.Receipt
  alias RealinvoiceCloud.Sales.Receipts

  @doc """
  Open invoices as of `as_of`, oldest due first. Each row has `:invoice`,
  `:customer`, `:due`, `:outstanding`, `:days_overdue` and `:bucket`.
  Filters: `:customer_id`.
  """
  def open_items(as_of \\ Date.utc_today(), filters \\ %{}) do
    invoices =
      Invoice
      |> where([i], i.status == "issued" and not is_nil(i.customer_id) and i.date <= ^as_of)
      |> where([i], i.payment_type not in ^Receipts.settled_at_sale())
      |> then(fn q ->
        case filters[:customer_id] do
          nil -> q
          id -> where(q, [i], i.customer_id == ^id)
        end
      end)
      |> Sales.with_credit_totals()
      |> preload(:customer)
      |> Repo.all()

    received = Receipts.received_by_invoice(Enum.map(invoices, & &1.id))

    invoices
    |> Enum.map(fn invoice ->
      owed = Receipts.outstanding(invoice, Map.get(received, invoice.id, Decimal.new(0)))
      due = invoice.due_date || Date.add(invoice.date, invoice.customer.credit_days || 0)
      {days, bucket} = Ageing.classify(due, as_of)

      %{
        invoice: invoice,
        customer: invoice.customer,
        due: due,
        outstanding: owed,
        days_overdue: days,
        bucket: bucket
      }
    end)
    |> Enum.filter(&Decimal.gt?(&1.outstanding, 0))
    |> Enum.sort_by(&{Date.to_gregorian_days(&1.due), &1.invoice.id})
  end

  @doc "Totals per customer, largest first, each with its ageing buckets."
  def by_customer(rows) do
    rows
    |> Enum.group_by(& &1.customer.id)
    |> Enum.map(fn {_id, items} ->
      %{customer: hd(items).customer, count: length(items), ageing: Ageing.totals(items)}
    end)
    |> Enum.sort_by(& &1.ageing.total, {:desc, Decimal})
  end

  @doc "Money received from a customer but not yet set against an invoice."
  def on_account(customer_id) do
    from(r in Receipt,
      left_join: a in assoc(r, :allocations),
      where: r.customer_id == ^customer_id and r.status == "active",
      group_by: r.id,
      select: {r.amount, r.tds_amount, coalesce(sum(a.amount), 0)}
    )
    |> Repo.all()
    |> Enum.reduce(Decimal.new("0.00"), fn {amount, tds, allocated}, acc ->
      acc |> Decimal.add(amount) |> Decimal.add(tds) |> Decimal.sub(allocated)
    end)
  end
end
