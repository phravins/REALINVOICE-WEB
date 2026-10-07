defmodule RealinvoiceCloud.Sales.Receipts do
  @moduledoc """
  Money received from customers, and how much of each invoice it settles.

  An invoice paid at the counter (Cash, Card or UPI) is settled when it is
  raised; only a credit sale to a named customer waits for a receipt. A
  receipt is allocated across that customer's open invoices — never more than
  an invoice still owes, and never more in total than was received plus any TDS
  the customer deducted. What is not allocated stays on account.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Invoice
  alias RealinvoiceCloud.Sales.Receipt
  alias RealinvoiceCloud.Sales.ReceiptAllocation

  @settled_at_sale ~w(Cash Card UPI)

  @doc "Payment types that mean the invoice was paid when it was raised."
  def settled_at_sale, do: @settled_at_sale

  @doc "Receipts, newest first. Filters: `:q` (customer or number), `:customer_id`."
  def list_receipts(filters \\ %{}) do
    Receipt
    |> join(:inner, [r], c in assoc(r, :customer), as: :customer)
    |> filter(filters)
    |> order_by([r], desc: r.date, desc: r.id)
    |> preload([:customer, allocations: :invoice])
    |> Repo.all()
  end

  defp filter(query, filters) do
    Enum.reduce(filters, query, fn
      {_k, v}, q when v in [nil, ""] ->
        q

      {k, v}, q when k in [:q, "q"] ->
        pattern = "%#{escape_like(v)}%"
        where(q, [r, customer: c], ilike(c.name, ^pattern) or ilike(r.number, ^pattern))

      {k, v}, q when k in [:customer_id, "customer_id"] ->
        where(q, [r], r.customer_id == ^v)

      _other, q ->
        q
    end)
  end

  def get_receipt!(id),
    do: Receipt |> preload([:customer, allocations: :invoice]) |> Repo.get!(id)

  @doc """
  What has been received against each of these invoices through active
  receipts, as `%{invoice_id => Decimal}`.
  """
  def received_by_invoice(invoice_ids) do
    from(a in ReceiptAllocation,
      join: r in assoc(a, :receipt),
      where: a.invoice_id in ^invoice_ids and r.status == "active",
      group_by: a.invoice_id,
      select: {a.invoice_id, sum(a.amount)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  What a customer still owes on an invoice: its net (after credit notes) less
  what receipts have settled. Zero for a cancelled invoice and for one paid at
  the counter.
  """
  def outstanding(%Invoice{} = invoice, received \\ nil) do
    cond do
      invoice.status == "cancelled" -> Decimal.new("0.00")
      invoice.payment_type in @settled_at_sale -> Decimal.new("0.00")
      is_nil(invoice.customer_id) -> Decimal.new("0.00")
      true -> Decimal.sub(Sales.net_total(invoice), received || received_for(invoice.id))
    end
  end

  defp received_for(id), do: Map.get(received_by_invoice([id]), id, Decimal.new("0.00"))

  @doc "A customer's invoices that still have something owing, oldest first."
  def open_invoices_for_customer(customer_id) do
    invoices =
      Invoice
      |> where([i], i.customer_id == ^customer_id and i.status == "issued")
      |> where([i], i.payment_type not in ^@settled_at_sale)
      |> Sales.with_credit_totals()
      |> order_by([i], asc: i.date, asc: i.id)
      |> Repo.all()

    received = received_by_invoice(Enum.map(invoices, & &1.id))

    invoices
    |> Enum.map(fn i -> {i, outstanding(i, Map.get(received, i.id, Decimal.new(0)))} end)
    |> Enum.filter(fn {_i, owed} -> Decimal.gt?(owed, 0) end)
  end

  @doc """
  Records a receipt. `allocations` is a list of `%{"invoice_id", "amount"}`;
  blank or zero amounts are ignored.
  """
  def create_receipt(%Scope{} = scope, attrs) do
    attrs = stringify(attrs)

    with :ok <- Permissions.authorize(scope, :manage_receipts),
         {:ok, date} <- parse_date(attrs["date"]),
         :ok <- Company.ensure_open(date) do
      allocations =
        attrs |> Map.get("allocations", []) |> list_of_maps() |> Enum.reject(&zero_amount?/1)

      Repo.transact(fn ->
        number = Company.next_number("receipt", date, Receipt, :number)

        changeset =
          Receipt.changeset(
            %Receipt{},
            Map.merge(attrs, %{
              "allocations" => allocations,
              "number" => number,
              "date" => date,
              "created_by" => scope.user.email
            })
          )

        with :ok <- check_allocations(changeset, allocations),
             {:ok, receipt} <- Repo.insert(changeset) do
          Audit.record!(scope, "receipt.create", receipt,
            summary: "Received Rs #{receipt.amount} (#{receipt.number})"
          )

          {:ok, receipt}
        end
      end)
      |> tap(fn
        {:ok, receipt} -> Sales.broadcast_receipt(receipt)
        _ -> :ok
      end)
    else
      :error -> {:error, :invalid_date}
      error -> error
    end
  end

  defp check_allocations(%{valid?: false}, _allocations), do: :ok

  defp check_allocations(changeset, allocations) do
    customer_id = Ecto.Changeset.get_field(changeset, :customer_id) |> to_int()
    total = Enum.reduce(allocations, Decimal.new(0), &Decimal.add(&2, to_decimal(&1["amount"])))

    available =
      Decimal.add(
        to_decimal(Ecto.Changeset.get_field(changeset, :amount)),
        to_decimal(Ecto.Changeset.get_field(changeset, :tds_amount))
      )

    ids = Enum.map(allocations, &to_int(&1["invoice_id"]))

    # Locked so two receipts saved at once cannot both settle the same balance.
    _locked = Invoice |> where([i], i.id in ^ids) |> lock("FOR UPDATE") |> Repo.all()

    invoices =
      Invoice
      |> where([i], i.id in ^ids)
      |> Sales.with_credit_totals()
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    received = received_by_invoice(ids)

    cond do
      Decimal.gt?(total, available) ->
        {:error, :over_allocated}

      Enum.any?(allocations, fn a ->
        invoice = Map.get(invoices, to_int(a["invoice_id"]))

        is_nil(invoice) or invoice.customer_id != customer_id or
            Decimal.gt?(
              to_decimal(a["amount"]),
              outstanding(invoice, Map.get(received, invoice.id, Decimal.new(0)))
            )
      end) ->
        {:error, :over_allocated}

      true ->
        :ok
    end
  end

  @doc "Cancels a receipt entered in error, re-opening what it settled. Owner only."
  def cancel_receipt(%Scope{} = scope, %Receipt{} = receipt, reason) do
    reason = if is_binary(reason), do: String.trim(reason), else: ""

    with :ok <- Permissions.authorize(scope, :delete_records),
         :ok <- if(receipt.status == "active", do: :ok, else: {:error, :cancelled}),
         :ok <- if(reason != "", do: :ok, else: {:error, :reason_required}),
         :ok <- Company.ensure_open(receipt.date) do
      Repo.transact(fn ->
        with {:ok, saved} <-
               receipt
               |> Ecto.Changeset.change(
                 status: "cancelled",
                 cancelled_at: DateTime.utc_now(:second),
                 cancel_reason: String.slice(reason, 0, 255)
               )
               |> Repo.update() do
          Audit.record!(scope, "receipt.cancel", saved,
            summary: "Cancelled receipt #{saved.number}: #{reason}"
          )

          {:ok, saved}
        end
      end)
      |> tap(fn
        {:ok, saved} -> Sales.broadcast_receipt(saved)
        _ -> :ok
      end)
    end
  end

  defp list_of_maps(list) when is_list(list), do: Enum.map(list, &stringify/1)

  defp list_of_maps(map) when is_map(map),
    do: map |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&stringify(elem(&1, 1)))

  defp list_of_maps(_), do: []

  defp zero_amount?(a), do: a["amount"] in [nil, ""] or Decimal.eq?(to_decimal(a["amount"]), 0)

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp parse_date(%Date{} = date), do: {:ok, date}
  defp parse_date(value) when is_binary(value) and value != "", do: Date.from_iso8601(value)
  defp parse_date(_), do: :error

  defp to_int(v) when is_integer(v), do: v

  defp to_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_int(_), do: nil

  defp to_decimal(nil), do: Decimal.new("0.00")
  defp to_decimal(""), do: Decimal.new("0.00")
  defp to_decimal(%Decimal{} = d), do: d
  defp to_decimal(v) when is_integer(v), do: Decimal.new(v)

  defp to_decimal(v) when is_binary(v) do
    case Decimal.parse(String.trim(v)) do
      {d, ""} -> d
      _ -> Decimal.new("0.00")
    end
  end

  defp escape_like(value) do
    value
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
