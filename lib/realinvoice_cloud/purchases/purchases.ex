defmodule RealinvoiceCloud.Purchases do
  @moduledoc """
  The buying side: vendors, expense categories, the bills vendors send, their
  attachments, and the payments that settle them.

  Every write takes a `%Scope{}`, is checked against
  `RealinvoiceCloud.Accounts.Permissions`, refused in a locked period, and
  audited in the same transaction.

  A bill's tax is worked out from its lines by `RealinvoiceCloud.Gst.Tax`:
  CGST + SGST when the vendor is in the business's own state, IGST otherwise.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Documents.Attachment
  alias RealinvoiceCloud.Documents.Attachments
  alias RealinvoiceCloud.Gst.Tax
  alias RealinvoiceCloud.Purchases.ExpenseCategory
  alias RealinvoiceCloud.Purchases.PaymentAllocation
  alias RealinvoiceCloud.Purchases.PurchaseBill
  alias RealinvoiceCloud.Purchases.Vendor
  alias RealinvoiceCloud.Purchases.VendorPayment
  alias RealinvoiceCloud.Repo

  @topic "purchases"

  def subscribe, do: Phoenix.PubSub.subscribe(RealinvoiceCloud.PubSub, @topic)
  defp broadcast(message), do: Phoenix.PubSub.broadcast(RealinvoiceCloud.PubSub, @topic, message)

  ## Vendors

  def list_vendors(filters \\ %{}) do
    Vendor
    |> filter_by_text(filters[:q] || filters["q"], [:name, :gstin, :phone])
    |> order_by([v], desc: v.active, asc: v.name)
    |> Repo.all()
  end

  def get_vendor!(id), do: Repo.get!(Vendor, id)

  def change_vendor(%Vendor{} = vendor, attrs \\ %{}), do: Vendor.changeset(vendor, attrs)

  def create_vendor(%Scope{} = scope, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_purchases) do
      changeset =
        %Vendor{created_by: scope.user.email}
        |> Vendor.changeset(attrs)

      audited(
        scope,
        "vendor.create",
        fn -> Repo.insert(changeset) end,
        &"Added vendor #{&1.name}"
      )
    end
  end

  def update_vendor(%Scope{} = scope, %Vendor{} = vendor, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_purchases) do
      changeset = Vendor.changeset(vendor, attrs)

      audited(
        scope,
        "vendor.update",
        fn -> Repo.update(changeset) end,
        &"Edited vendor #{&1.name}",
        changes: Audit.diff(changeset)
      )
    end
  end

  @doc "Deletes a vendor with no bills or payments. Owner only."
  def delete_vendor(%Scope{} = scope, %Vendor{} = vendor) do
    with :ok <- Permissions.authorize(scope, :delete_records) do
      changeset =
        vendor
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.foreign_key_constraint(:id,
          name: :purchase_bills_vendor_id_fkey,
          message: "has bills and cannot be deleted"
        )
        |> Ecto.Changeset.foreign_key_constraint(:id,
          name: :vendor_payments_vendor_id_fkey,
          message: "has payments and cannot be deleted"
        )

      audited(
        scope,
        "vendor.delete",
        fn -> Repo.delete(changeset) end,
        &"Deleted vendor #{&1.name}"
      )
    end
  end

  ## Expense categories

  @defaults [
    {"Goods for resale", "purchase", 18, true},
    {"Raw materials", "purchase", 18, true},
    {"Rent", "expense", 18, true},
    {"Professional fees", "expense", 18, true},
    {"Freight & transport", "expense", 5, true},
    {"Office supplies", "expense", 18, true},
    {"Repairs & maintenance", "expense", 18, true},
    {"Food & refreshments", "expense", 5, false}
  ]

  @doc "Every category, the starter set created on first use."
  def list_categories(opts \\ []) do
    unless Repo.exists?(ExpenseCategory) do
      now = DateTime.utc_now(:second)

      Repo.insert_all(
        ExpenseCategory,
        Enum.map(@defaults, fn {name, kind, rate, itc} ->
          %{
            name: name,
            kind: kind,
            default_tax_rate: Decimal.new(rate),
            itc_eligible: itc,
            active: true,
            inserted_at: now,
            updated_at: now
          }
        end),
        on_conflict: :nothing
      )
    end

    ExpenseCategory
    |> then(&if(opts[:active_only], do: where(&1, [c], c.active), else: &1))
    |> order_by([c], asc: c.kind, asc: c.name)
    |> Repo.all()
  end

  def get_category!(id), do: Repo.get!(ExpenseCategory, id)

  def change_category(%ExpenseCategory{} = category, attrs \\ %{}),
    do: ExpenseCategory.changeset(category, attrs)

  def create_category(%Scope{} = scope, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_purchases) do
      changeset = ExpenseCategory.changeset(%ExpenseCategory{}, attrs)

      audited(
        scope,
        "category.create",
        fn -> Repo.insert(changeset) end,
        &"Added category #{&1.name}"
      )
    end
  end

  def update_category(%Scope{} = scope, %ExpenseCategory{} = category, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_purchases) do
      changeset = ExpenseCategory.changeset(category, attrs)

      audited(
        scope,
        "category.update",
        fn -> Repo.update(changeset) end,
        &"Edited category #{&1.name}",
        changes: Audit.diff(changeset)
      )
    end
  end

  ## Purchase bills

  @doc """
  Bills, newest first, with `paid_total` filled in. Filters: `:q` (vendor or
  bill number), `:vendor_id`, `:from`, `:to`, `:status` (`"open"`,
  `"cancelled"`, `"unpaid"`).
  """
  def list_bills(filters \\ %{}) do
    PurchaseBill
    |> with_paid_totals()
    |> join(:inner, [b], v in assoc(b, :vendor), as: :vendor)
    |> filter_bills(filters)
    |> order_by([b], desc: b.bill_date, desc: b.id)
    |> preload(:vendor)
    |> Repo.all()
  end

  defp with_paid_totals(query) do
    paid =
      from a in PaymentAllocation,
        join: p in assoc(a, :vendor_payment),
        where: p.status == "active",
        group_by: a.purchase_bill_id,
        select: %{purchase_bill_id: a.purchase_bill_id, total: sum(a.amount)}

    from b in query,
      left_join: p in subquery(paid),
      on: p.purchase_bill_id == b.id,
      select_merge: %{paid_total: coalesce(p.total, 0)}
  end

  defp filter_bills(query, filters) do
    Enum.reduce(filters, query, fn
      {_k, v}, q when v in [nil, ""] ->
        q

      {k, v}, q when k in [:q, "q"] ->
        pattern = "%#{escape_like(v)}%"

        where(
          q,
          [b, vendor: v],
          ilike(b.bill_no, ^pattern) or ilike(b.reference, ^pattern) or ilike(v.name, ^pattern)
        )

      {k, v}, q when k in [:vendor_id, "vendor_id"] ->
        where(q, [b], b.vendor_id == ^v)

      {k, v}, q when k in [:from, "from"] ->
        with {:ok, d} <- to_date(v), do: where(q, [b], b.bill_date >= ^d), else: (_ -> q)

      {k, v}, q when k in [:to, "to"] ->
        with {:ok, d} <- to_date(v), do: where(q, [b], b.bill_date <= ^d), else: (_ -> q)

      {k, "unpaid"}, q when k in [:status, "status"] ->
        where(q, [b], b.status == "open")

      {k, v}, q when k in [:status, "status"] ->
        where(q, [b], b.status == ^v)

      _other, q ->
        q
    end)
  end

  def get_bill!(id) do
    PurchaseBill
    |> with_paid_totals()
    |> preload([:vendor, lines: :category, attachments: ^from(a in Attachment, order_by: a.id)])
    |> Repo.get!(id)
  end

  @doc "What is still owed on a bill."
  def bill_outstanding(%PurchaseBill{status: "cancelled"}), do: Decimal.new("0.00")

  def bill_outstanding(%PurchaseBill{} = bill),
    do: Decimal.sub(bill.grand_total, to_decimal(bill.paid_total))

  def change_bill(%PurchaseBill{} = bill, attrs \\ %{}), do: PurchaseBill.changeset(bill, attrs)

  @doc """
  Records a vendor's bill. Totals come from the lines; the office reference is
  allocated from its number series; the same vendor bill number twice in one
  financial year is refused.
  """
  def create_bill(%Scope{} = scope, attrs) do
    attrs = stringify(attrs)

    with :ok <- Permissions.authorize(scope, :manage_purchases),
         {:ok, date} <- parse_date(attrs["bill_date"]),
         :ok <- Company.ensure_open(date) do
      vendor = attrs["vendor_id"] && Repo.get(Vendor, attrs["vendor_id"])

      priced =
        attrs
        |> price_bill(vendor)
        |> Map.merge(%{
          "bill_date" => date,
          "fy_start" => FinancialYear.start_of(date),
          "created_by" => scope.user.email
        })

      insert_bill(scope, priced, 2)
    else
      :error -> {:error, :invalid_date}
      error -> error
    end
  end

  defp insert_bill(scope, attrs, attempts) do
    result =
      Repo.transact(fn ->
        reference =
          Company.next_number("purchase_bill", attrs["bill_date"], PurchaseBill, :reference)

        with {:ok, bill} <-
               %PurchaseBill{}
               |> PurchaseBill.changeset(Map.put(attrs, "reference", reference))
               |> Repo.insert() do
          Audit.record!(scope, "bill.create", bill,
            summary:
              "Recorded bill #{bill.bill_no} (#{bill.reference}) for Rs #{bill.grand_total}"
          )

          {:ok, bill}
        end
      end)

    case result do
      {:ok, bill} ->
        bill = get_bill!(bill.id)
        broadcast({:bill_saved, bill})
        {:ok, bill}

      {:error, %Ecto.Changeset{errors: errors} = changeset} ->
        if attempts > 1 and Keyword.has_key?(errors, :reference),
          do: insert_bill(scope, attrs, attempts - 1),
          else: {:error, changeset}

      error ->
        error
    end
  end

  @doc "Corrects a bill that has no payments against it."
  def update_bill(%Scope{} = scope, %PurchaseBill{} = bill, attrs) do
    attrs = stringify(attrs) |> Map.drop(~w(reference created_by fy_start))

    with :ok <- Permissions.authorize(scope, :manage_purchases),
         :ok <- editable(bill),
         {:ok, date} <- parse_date(attrs["bill_date"] || bill.bill_date),
         :ok <- Company.ensure_open([bill.bill_date, date]) do
      vendor = Repo.get(Vendor, attrs["vendor_id"] || bill.vendor_id)
      bill = Repo.preload(bill, :lines)

      priced =
        attrs
        |> Map.put_new(
          "lines",
          Enum.map(
            bill.lines,
            &Map.take(&1, [
              :id,
              :category_id,
              :item_id,
              :description,
              :hsn_sac,
              :qty,
              :rate,
              :tax_rate
            ])
          )
        )
        |> price_bill(vendor)
        |> Map.merge(%{"bill_date" => date, "fy_start" => FinancialYear.start_of(date)})

      changeset = PurchaseBill.changeset(bill, priced)

      audited(
        scope,
        "bill.update",
        fn -> Repo.update(changeset) end,
        &"Edited bill #{&1.bill_no}",
        changes: Audit.diff(changeset)
      )
      |> tap(fn
        {:ok, saved} -> broadcast({:bill_saved, saved})
        _ -> :ok
      end)
    else
      :error -> {:error, :invalid_date}
      error -> error
    end
  end

  @doc "Cancels a bill entered in error. Refused once anything has been paid."
  def cancel_bill(%Scope{} = scope, %PurchaseBill{} = bill, reason) do
    reason = blank_to_nil(reason)

    with :ok <- Permissions.authorize(scope, :manage_purchases),
         :ok <- editable(bill),
         :ok <- if(reason, do: :ok, else: {:error, :reason_required}),
         :ok <- Company.ensure_open(bill.bill_date) do
      changeset =
        Ecto.Changeset.change(bill,
          status: "cancelled",
          cancelled_at: DateTime.utc_now(:second),
          cancel_reason: String.slice(reason, 0, 255)
        )

      audited(
        scope,
        "bill.cancel",
        fn -> Repo.update(changeset) end,
        &"Cancelled bill #{&1.bill_no}: #{reason}"
      )
    end
  end

  defp editable(%PurchaseBill{status: "cancelled"}), do: {:error, :cancelled}

  defp editable(%PurchaseBill{id: id}) do
    paid =
      Repo.exists?(
        from a in PaymentAllocation,
          join: p in assoc(a, :vendor_payment),
          where: a.purchase_bill_id == ^id and p.status == "active"
      )

    if paid, do: {:error, :has_payments}, else: :ok
  end

  # Lines priced with the same arithmetic as sales; the vendor's state against
  # the business's own decides CGST + SGST or IGST.
  defp price_bill(attrs, vendor) do
    lines = attrs |> Map.get("lines", []) |> normalise_lines()
    totals = Tax.totals(lines, vendor && vendor.state)

    priced_lines =
      lines
      |> Enum.zip(totals.lines)
      |> Enum.map(fn {line, priced} ->
        line
        |> Map.take(~w(id category_id item_id description hsn_sac))
        |> Map.merge(%{
          "qty" => priced.qty,
          "rate" => priced.rate,
          "tax_rate" => priced.tax_rate,
          "line_total" => priced.line_total
        })
      end)

    attrs
    |> Map.put("lines", priced_lines)
    |> Map.put("place_of_supply", Company.home_state())
    |> Map.merge(
      Map.new(Map.take(totals, [:subtotal, :cgst, :sgst, :igst, :round_off, :grand_total]), fn {k,
                                                                                                v} ->
        {to_string(k), v}
      end)
    )
  end

  defp normalise_lines(lines) when is_map(lines),
    do: lines |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)) |> normalise_lines()

  defp normalise_lines(lines) when is_list(lines) do
    lines
    |> Enum.map(&stringify/1)
    |> Enum.reject(
      &(blank_to_nil(&1["description"]) == nil and blank_to_nil(&1["category_id"]) == nil)
    )
  end

  ## Attachments

  @doc "Attaches a file to a bill. See `RealinvoiceCloud.Documents.Attachments`."
  def add_attachment(%Scope{} = scope, %PurchaseBill{} = bill, upload) do
    with :ok <- Permissions.authorize(scope, :manage_purchases),
         {:ok, attachment} <- Attachments.store(bill.id, upload, scope.user.email) do
      Audit.record(scope, "bill.attach", bill,
        summary: "Attached #{attachment.filename} to #{bill.bill_no}"
      )

      {:ok, attachment}
    end
  end

  def remove_attachment(%Scope{} = scope, %Attachment{} = attachment) do
    with :ok <- Permissions.authorize(scope, :manage_purchases),
         {:ok, deleted} <- Attachments.delete(attachment) do
      Audit.record(scope, "bill.detach", {"purchase_bill", deleted.purchase_bill_id},
        summary: "Removed attachment #{deleted.filename}"
      )

      {:ok, deleted}
    end
  end

  ## Vendor payments

  def list_payments(filters \\ %{}) do
    VendorPayment
    |> join(:inner, [p], v in assoc(p, :vendor), as: :vendor)
    |> then(fn q ->
      case filters[:q] || filters["q"] do
        v when v in [nil, ""] ->
          q

        v ->
          where(
            q,
            [p, vendor: vd],
            ilike(vd.name, ^"%#{escape_like(v)}%") or ilike(p.number, ^"%#{escape_like(v)}%")
          )
      end
    end)
    |> order_by([p], desc: p.date, desc: p.id)
    |> preload([:vendor, allocations: :purchase_bill])
    |> Repo.all()
  end

  def get_payment!(id),
    do: VendorPayment |> preload([:vendor, allocations: :purchase_bill]) |> Repo.get!(id)

  @doc "A vendor's bills that still have something owing, oldest first."
  def open_bills_for_vendor(vendor_id) do
    PurchaseBill
    |> with_paid_totals()
    |> where([b], b.vendor_id == ^vendor_id and b.status == "open")
    |> order_by([b], asc: b.bill_date, asc: b.id)
    |> Repo.all()
    |> Enum.filter(&Decimal.gt?(bill_outstanding(&1), 0))
  end

  @doc """
  Records a payment to a vendor, allocated across their bills. Each
  allocation must be one of that vendor's open bills and no more than it owes;
  together they may not exceed what was paid plus TDS deducted.
  """
  def create_payment(%Scope{} = scope, attrs) do
    attrs = stringify(attrs)

    with :ok <- Permissions.authorize(scope, :manage_purchases),
         {:ok, date} <- parse_date(attrs["date"]),
         :ok <- Company.ensure_open(date) do
      allocations =
        attrs |> Map.get("allocations", []) |> list_of_maps() |> Enum.reject(&zero_amount?/1)

      Repo.transact(fn ->
        number = Company.next_number("vendor_payment", date, VendorPayment, :number)

        changeset =
          VendorPayment.changeset(
            %VendorPayment{},
            Map.merge(attrs, %{
              "allocations" => allocations,
              "number" => number,
              "date" => date,
              "created_by" => scope.user.email
            })
          )

        with :ok <- check_bill_allocations(changeset, allocations),
             {:ok, payment} <- Repo.insert(changeset) do
          Audit.record!(scope, "payment.create", payment,
            summary: "Paid Rs #{payment.amount} (#{payment.number})"
          )

          {:ok, payment}
        end
      end)
      |> tap(fn
        {:ok, payment} -> broadcast({:payment_saved, payment})
        _ -> :ok
      end)
    else
      :error -> {:error, :invalid_date}
      error -> error
    end
  end

  defp check_bill_allocations(changeset, allocations) do
    vendor_id = Ecto.Changeset.get_field(changeset, :vendor_id)
    total = sum_decimal(allocations, & &1["amount"])

    available =
      Decimal.add(
        to_decimal(Ecto.Changeset.get_field(changeset, :amount)),
        to_decimal(Ecto.Changeset.get_field(changeset, :tds_amount))
      )

    ids = Enum.map(allocations, &to_int(&1["purchase_bill_id"]))

    bills =
      PurchaseBill
      |> where([b], b.id in ^ids)
      |> lock("FOR UPDATE")
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    paid = paid_by_bill(ids)

    cond do
      not changeset.valid? ->
        :ok

      Decimal.gt?(total, available) ->
        {:error, :over_allocated}

      Enum.any?(allocations, fn a ->
        bill = Map.get(bills, to_int(a["purchase_bill_id"]))

        is_nil(bill) or bill.vendor_id != to_int(vendor_id) or bill.status != "open" or
            Decimal.gt?(
              to_decimal(a["amount"]),
              Decimal.sub(bill.grand_total, Map.get(paid, bill.id, Decimal.new(0)))
            )
      end) ->
        {:error, :over_allocated}

      true ->
        :ok
    end
  end

  defp paid_by_bill(ids) do
    from(a in PaymentAllocation,
      join: p in assoc(a, :vendor_payment),
      where: a.purchase_bill_id in ^ids and p.status == "active",
      group_by: a.purchase_bill_id,
      select: {a.purchase_bill_id, sum(a.amount)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc "Cancels a payment entered in error, releasing its bills. Owner only."
  def cancel_payment(%Scope{} = scope, %VendorPayment{} = payment, reason) do
    reason = blank_to_nil(reason)

    with :ok <- Permissions.authorize(scope, :delete_records),
         :ok <- if(payment.status == "active", do: :ok, else: {:error, :cancelled}),
         :ok <- if(reason, do: :ok, else: {:error, :reason_required}),
         :ok <- Company.ensure_open(payment.date) do
      changeset =
        Ecto.Changeset.change(payment,
          status: "cancelled",
          cancelled_at: DateTime.utc_now(:second),
          cancel_reason: String.slice(reason, 0, 255)
        )

      audited(
        scope,
        "payment.cancel",
        fn -> Repo.update(changeset) end,
        &"Cancelled payment #{&1.number}: #{reason}"
      )
    end
  end

  ## Helpers

  defp audited(scope, action, write, summary, opts \\ []) do
    Repo.transact(fn ->
      with {:ok, record} <- write.() do
        Audit.record!(scope, action, record, Keyword.put(opts, :summary, summary.(record)))
        {:ok, record}
      end
    end)
  end

  defp filter_by_text(query, value, _fields) when value in [nil, ""], do: query

  defp filter_by_text(query, value, fields) do
    pattern = "%#{escape_like(value)}%"

    Enum.reduce(fields, dynamic(false), fn field, acc ->
      dynamic([r], ^acc or ilike(field(r, ^field), ^pattern))
    end)
    |> then(&where(query, ^&1))
  end

  defp list_of_maps(list) when is_list(list), do: Enum.map(list, &stringify/1)

  defp list_of_maps(map) when is_map(map),
    do: map |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&stringify(elem(&1, 1)))

  defp list_of_maps(_), do: []

  defp zero_amount?(allocation) do
    allocation["amount"] in [nil, ""] or Decimal.eq?(to_decimal(allocation["amount"]), 0)
  end

  defp stringify(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)

  defp parse_date(%Date{} = date), do: {:ok, date}
  defp parse_date(value) when is_binary(value) and value != "", do: Date.from_iso8601(value)
  defp parse_date(_), do: :error

  defp to_date(%Date{} = d), do: {:ok, d}
  defp to_date(v) when is_binary(v), do: Date.from_iso8601(v)
  defp to_date(_), do: :error

  defp to_int(v) when is_integer(v), do: v
  defp to_int(v) when is_binary(v), do: String.to_integer(v)
  defp to_int(_), do: nil

  defp to_decimal(nil), do: Decimal.new("0.00")
  defp to_decimal(""), do: Decimal.new("0.00")
  defp to_decimal(%Decimal{} = d), do: d
  defp to_decimal(v) when is_integer(v), do: Decimal.new(v)
  defp to_decimal(v) when is_float(v), do: Decimal.from_float(v)

  defp to_decimal(v) when is_binary(v) do
    case Decimal.parse(String.trim(v)) do
      {d, ""} -> d
      _ -> Decimal.new("0.00")
    end
  end

  defp sum_decimal(list, fun),
    do: Enum.reduce(list, Decimal.new("0.00"), &Decimal.add(&2, to_decimal(fun.(&1))))

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      t -> t
    end
  end

  defp blank_to_nil(v), do: v

  defp escape_like(value) do
    value
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
