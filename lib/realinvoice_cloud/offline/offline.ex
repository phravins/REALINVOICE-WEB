defmodule RealinvoiceCloud.Offline do
  @moduledoc """
  The web app's offline mode (see docs/OFFLINE.md).

  A signed-in browser keeps a copy of what its user may see in IndexedDB, and
  records writes made without a network in an outbox. This module is the
  server half of that:

    * `snapshot/2` — what the browser should hold, filtered by role.
    * `apply_ops/2` — replays the outbox through the **same office context
      functions the online pages use**, with the user's own `%Scope{}`. So an
      offline write is authorised, audited, checked against the period lock,
      numbered and GST-priced exactly as an online one; nothing here writes a
      business table directly.

  ## Replay rules

    * **Idempotent.** An operation that took effect is recorded in
      `offline_ops` under `(user, op_id)`, in the same transaction as the write.
      Sent again — a lost response, a second tab — it returns the stored
      outcome and writes nothing.
    * **References** to records created offline are the creating operation's
      `op_id` (`customer_ref`, `item_ref`, `invoice_ref`), resolved among the
      same user's applied operations only. A record that is already on the
      server is named by its `id`.
    * **Conflicts.** An update carries the `updated_at` it was made from. If the
      record has changed on the server since, the answer is `conflict` with the
      server's copy, unless the user chose to overwrite it (`force`).
    * A refused operation (validation, period lock, role) writes nothing and is
      not recorded, so once corrected it can be sent again.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Accounts.{Permissions, Scope}
  alias RealinvoiceCloud.Catalogue
  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Connectivity.Tombstone
  alias RealinvoiceCloud.Offline.Op
  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.{ExpenseCategory, PurchaseBill, Vendor, VendorPayment}
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.{Customer, Invoice, InvoiceLine, Receipt, Receipts, Receivables}

  @window_days 120
  @max_documents 2000
  @max_ops 100
  @overlap_ms 2000

  @kinds ~w(customer.create customer.update item.create item.update invoice.create receipt.create
             vendor.create vendor.update bill.create payment.create)

  @doc "The operation kinds a browser may send."
  def kinds, do: @kinds

  @doc "The most operations one push may carry."
  def max_ops, do: @max_ops

  ## What the browser holds

  @doc """
  Who is signed in and what the offline screens need to know about the
  business.
  """
  def session(%Scope{user: user} = scope) do
    profile = Company.profile()

    %{
      user: %{
        email: user.email,
        role: user.role,
        can: Enum.filter(Permissions.actions(), &Permissions.can?(scope, &1))
      },
      company: %{
        name: profile.trade_name || profile.legal_name,
        home_state: Company.home_state(),
        gstin: profile.gstin
      },
      server_time_ms: System.system_time(:millisecond)
    }
  end

  @doc """
  What the browser should hold, changed since `since_ms` (0 for everything).

  Customers and items come as changes since the cursor, with deletions.
  Invoices and receipts come whole for the window the offline screens show
  (the last #{@window_days} days, plus every invoice still owed), because what
  is owed on an invoice moves when a receipt arrives without the invoice
  itself changing. Each block is present only when the role may see it.
  """
  def snapshot(%Scope{} = scope, since_ms) when is_integer(since_ms) do
    now_ms = System.system_time(:millisecond)
    since = if since_ms > 0, do: DateTime.from_unix!(since_ms - @overlap_ms, :millisecond)

    base = %{next_since: now_ms, full: is_nil(since), deleted: %{customers: [], items: []}}

    base
    |> put_if(Permissions.can?(scope, :view_sales), fn snap ->
      snap
      |> Map.put(:customers, scope |> customers(since) |> Enum.map(&render_customer/1))
      |> Map.put(:invoices, Enum.map(invoices(), &render_invoice/1))
      |> Map.put(:receipts, Enum.map(receipts(), &render_receipt/1))
      |> put_in([:deleted, :customers], deleted("customers", since_ms))
    end)
    |> put_if(Permissions.can?(scope, :view_purchases), fn snap ->
      # Vendors and categories are few and have no deletion journal, so they come
      # whole each time; bills and payments come whole for the window, like sales.
      snap
      |> Map.put(
        :vendors,
        Enum.map(Repo.all(from v in Vendor, order_by: v.name), &render_vendor/1)
      )
      |> Map.put(:categories, Enum.map(Purchases.list_categories(), &render_category/1))
      |> Map.put(:bills, Enum.map(bills(), &render_bill/1))
      |> Map.put(:vendor_payments, Enum.map(vendor_payments(), &render_vendor_payment/1))
    end)
    |> put_if(Permissions.can?(scope, :view_catalogue), fn snap ->
      snap
      |> Map.put(:items, since |> items() |> Enum.map(&render_item/1))
      |> put_in([:deleted, :items], deleted("items", since_ms))
    end)
  end

  defp put_if(map, true, fun), do: fun.(map)
  defp put_if(map, false, _fun), do: map

  defp customers(_scope, since) do
    Customer
    |> changed_since(since)
    |> order_by([c], asc: c.name)
    |> Repo.all()
  end

  defp items(since) do
    Item
    |> changed_since(since)
    |> order_by([i], asc: i.item_code)
    |> Repo.all()
  end

  defp changed_since(query, nil), do: query
  defp changed_since(query, since), do: where(query, [r], r.updated_at >= ^since)

  defp deleted(_table, 0), do: []

  defp deleted(table, since_ms) do
    Repo.all(
      from t in Tombstone,
        where: t.table_name == ^table and t.deleted_at_ms >= ^(since_ms - @overlap_ms),
        select: t.uid
    )
  end

  defp invoices do
    from_date = Date.add(Date.utc_today(), -@window_days)
    open_ids = Receivables.open_items() |> Enum.map(& &1.invoice.id)

    invoices =
      Invoice
      |> where([i], i.date >= ^from_date or i.id in ^open_ids)
      |> Sales.with_credit_totals()
      |> order_by([i], desc: i.date, desc: i.id)
      |> limit(@max_documents)
      |> preload([:customer, lines: ^from(l in InvoiceLine, preload: :item, order_by: l.id)])
      |> Repo.all()

    received = Receipts.received_by_invoice(Enum.map(invoices, & &1.id))

    Enum.map(invoices, fn invoice ->
      {invoice, Receipts.outstanding(invoice, Map.get(received, invoice.id, Decimal.new(0)))}
    end)
  end

  defp bills do
    from_date = Date.add(Date.utc_today(), -@window_days)

    Purchases.list_bills(%{})
    |> Enum.filter(fn bill ->
      Date.compare(bill.bill_date, from_date) != :lt or
        Decimal.gt?(Purchases.bill_outstanding(bill), 0)
    end)
    |> Enum.take(@max_documents)
    |> Repo.preload(lines: :category)
  end

  defp vendor_payments do
    from_date = Date.add(Date.utc_today(), -@window_days)

    VendorPayment
    |> where([p], p.date >= ^from_date)
    |> order_by([p], desc: p.date, desc: p.id)
    |> limit(@max_documents)
    |> preload([:vendor, :allocations])
    |> Repo.all()
  end

  defp receipts do
    from_date = Date.add(Date.utc_today(), -@window_days)

    Receipt
    |> where([r], r.date >= ^from_date)
    |> order_by([r], desc: r.date, desc: r.id)
    |> limit(@max_documents)
    |> preload([:customer, :allocations])
    |> Repo.all()
  end

  ## Rendering — the shapes the browser stores

  @doc false
  def render_customer(%Customer{} = c) do
    %{
      id: c.id,
      uid: c.uid,
      name: c.name,
      mobile: c.mobile,
      email: c.email,
      gstin: c.gstin,
      pan: c.pan,
      place_of_supply: c.place_of_supply,
      address: c.address,
      credit_days: c.credit_days,
      store_node_id: c.store_node_id,
      updated_at: c.updated_at
    }
  end

  @doc false
  def render_item(%Item{} = i) do
    %{
      id: i.id,
      uid: i.uid,
      item_code: i.item_code,
      description: i.description,
      rate: i.rate,
      tax_rate: i.tax_rate,
      uom: i.uom,
      hsn_sac: i.hsn_sac,
      kind: i.kind,
      store_node_id: i.store_node_id,
      updated_at: i.updated_at
    }
  end

  @doc false
  def render_invoice({%Invoice{} = inv, outstanding}) do
    %{
      id: inv.id,
      uid: inv.uid,
      invoice_no: inv.invoice_no,
      date: inv.date,
      customer_id: inv.customer_id,
      customer_name: inv.customer && inv.customer.name,
      payment_type: inv.payment_type,
      subtotal: inv.subtotal,
      cgst: inv.cgst,
      sgst: inv.sgst,
      igst: inv.igst,
      round_off: inv.round_off,
      grand_total: inv.grand_total,
      net_total: Sales.net_total(inv),
      outstanding: outstanding,
      status: inv.status,
      store_node_id: inv.store_node_id,
      lines:
        Enum.map(inv.lines, fn l ->
          %{
            item_id: l.item_id,
            item_code: l.item && l.item.item_code,
            description: l.item && l.item.description,
            qty: l.qty,
            rate: l.rate,
            tax_rate: l.tax_rate,
            discount: l.discount,
            line_total: l.line_total
          }
        end),
      updated_at: inv.updated_at
    }
  end

  @doc false
  def render_vendor(%Vendor{} = v) do
    %{
      id: v.id,
      name: v.name,
      gstin: v.gstin,
      pan: v.pan,
      state: v.state,
      address: v.address,
      phone: v.phone,
      email: v.email,
      payment_terms_days: v.payment_terms_days,
      active: v.active,
      updated_at: v.updated_at
    }
  end

  @doc false
  def render_category(%ExpenseCategory{} = c) do
    %{
      id: c.id,
      name: c.name,
      kind: c.kind,
      default_tax_rate: c.default_tax_rate,
      active: c.active
    }
  end

  @doc false
  def render_bill(%PurchaseBill{} = b) do
    %{
      id: b.id,
      reference: b.reference,
      bill_no: b.bill_no,
      bill_date: b.bill_date,
      due_date: b.due_date,
      vendor_id: b.vendor_id,
      vendor_name: b.vendor && b.vendor.name,
      subtotal: b.subtotal,
      cgst: b.cgst,
      sgst: b.sgst,
      igst: b.igst,
      round_off: b.round_off,
      grand_total: b.grand_total,
      outstanding: Purchases.bill_outstanding(b),
      status: b.status,
      lines:
        Enum.map(b.lines, fn l ->
          %{
            category_id: l.category_id,
            category: l.category && l.category.name,
            description: l.description,
            hsn_sac: l.hsn_sac,
            qty: l.qty,
            rate: l.rate,
            tax_rate: l.tax_rate,
            line_total: l.line_total
          }
        end),
      updated_at: b.updated_at
    }
  end

  @doc false
  def render_vendor_payment(%VendorPayment{} = p) do
    %{
      id: p.id,
      number: p.number,
      date: p.date,
      vendor_id: p.vendor_id,
      vendor_name: p.vendor && p.vendor.name,
      mode: p.mode,
      reference: p.reference,
      amount: p.amount,
      tds_amount: p.tds_amount,
      status: p.status,
      allocations: Enum.map(p.allocations, &%{bill_id: &1.purchase_bill_id, amount: &1.amount}),
      updated_at: p.updated_at
    }
  end

  @doc false
  def render_receipt(%Receipt{} = r) do
    %{
      id: r.id,
      number: r.number,
      date: r.date,
      customer_id: r.customer_id,
      customer_name: r.customer && r.customer.name,
      mode: r.mode,
      reference: r.reference,
      amount: r.amount,
      tds_amount: r.tds_amount,
      status: r.status,
      allocations: Enum.map(r.allocations, &%{invoice_id: &1.invoice_id, amount: &1.amount}),
      updated_at: r.updated_at
    }
  end

  ## Replaying the outbox

  @doc """
  Applies a browser's queued operations, in order, one result per operation:
  `%{op_id, status, record | errors | server}` with status `applied`,
  `rejected`, `conflict` or `waiting`.
  """
  def apply_ops(%Scope{} = scope, ops) when is_list(ops) do
    if length(ops) > @max_ops do
      {:error, "a push may carry at most #{@max_ops} operations"}
    else
      {:ok, Enum.map(ops, &apply_op(scope, &1))}
    end
  end

  def apply_ops(%Scope{}, _ops), do: {:error, "ops must be a list"}

  defp apply_op(scope, %{"op_id" => op_id, "kind" => kind} = op) when kind in @kinds do
    case Ecto.UUID.cast(op_id) do
      {:ok, op_id} ->
        case stored(scope, op_id) do
          %Op{} = done -> replayed(done)
          nil -> run(scope, op_id, kind, Map.get(op, "payload") || %{}, op)
        end

      :error ->
        %{op_id: op_id, status: "rejected", errors: %{base: ["op_id must be a UUID"]}}
    end
  end

  defp apply_op(_scope, op) do
    %{
      op_id: is_map(op) && op["op_id"],
      status: "rejected",
      errors: %{base: ["kind must be one of: #{Enum.join(@kinds, ", ")}"]}
    }
  end

  defp stored(%Scope{user: user}, op_id) do
    Repo.get_by(Op, user_id: user.id, op_id: op_id, status: "applied")
  end

  defp replayed(%Op{} = op) do
    %{op_id: op.op_id, status: "applied", replayed: true, record: render_stored(op)}
  end

  # The write and the record of it commit together, so a write is never
  # recorded without happening, nor happens without being recorded. A second
  # request carrying the same operation waits on the unique index and then
  # finds it already done.
  defp run(scope, op_id, kind, payload, op) do
    Repo.transaction(fn ->
      claim =
        Repo.insert(
          %Op{user_id: scope.user.id, op_id: op_id, kind: kind, status: "applied"},
          on_conflict: :nothing,
          conflict_target: [:user_id, :op_id]
        )

      case claim do
        {:ok, %Op{id: nil}} ->
          :replay

        {:ok, claimed} ->
          case perform(scope, kind, payload, op) do
            {:ok, type, record} ->
              claimed
              |> Ecto.Changeset.change(record_type: type, record_id: record.id)
              |> Repo.update!()

              {:applied, type, record}

            # A context function says no with {:error, reason}; the other
            # refusals (a conflict, a reference still waiting) are already bare.
            {:error, reason} ->
              Repo.rollback(reason)

            other ->
              Repo.rollback(other)
          end
      end
    end)
    |> case do
      {:ok, :replay} ->
        replayed(stored(scope, op_id))

      {:ok, {:applied, type, record}} ->
        %{op_id: op_id, status: "applied", record: render(type, record)}

      {:error, {:conflict, type, current}} ->
        %{op_id: op_id, status: "conflict", server: render(type, current)}

      {:error, {:waiting, message}} ->
        %{op_id: op_id, status: "waiting", errors: %{base: [message]}}

      {:error, reason} ->
        %{op_id: op_id, status: "rejected", errors: errors(reason)}
    end
  end

  defp perform(scope, "customer.create", payload, _op) do
    attrs = Map.take(payload, ~w(name mobile email gstin pan place_of_supply address credit_days))
    tagged(Sales.create_customer(scope, attrs), "customer")
  end

  defp perform(scope, "customer.update", payload, op) do
    with {:ok, customer} <- target(scope, Customer, payload, "customer"),
         :ok <- unchanged_since(customer, op, "customer") do
      attrs =
        Map.take(payload, ~w(name mobile email gstin pan place_of_supply address credit_days))

      tagged(Sales.update_customer(scope, customer, attrs), "customer")
    end
  end

  defp perform(scope, "item.create", payload, _op) do
    attrs = Map.take(payload, ~w(item_code description rate tax_rate uom hsn_sac kind))
    tagged(Catalogue.create_item(scope, attrs), "item")
  end

  defp perform(scope, "item.update", payload, op) do
    with {:ok, item} <- target(scope, Item, payload, "item"),
         :ok <- unchanged_since(item, op, "item") do
      attrs = Map.take(payload, ~w(item_code description rate tax_rate uom hsn_sac kind))
      tagged(Catalogue.update_item(scope, item, attrs), "item")
    end
  end

  defp perform(scope, "invoice.create", payload, _op) do
    with {:ok, customer_id} <- reference(scope, payload, "customer", "customer", true),
         {:ok, lines} <- invoice_lines(scope, payload["lines"]) do
      attrs =
        payload
        |> Map.take(~w(date payment_type due_date reference_no notes reverse_charge))
        |> Map.put("customer_id", customer_id)
        |> Map.put("lines", lines)

      tagged(Sales.create_manual_invoice(scope, attrs), "invoice")
    end
  end

  defp perform(scope, "receipt.create", payload, _op) do
    with {:ok, customer_id} <- reference(scope, payload, "customer", "customer", true),
         {:ok, allocations} <- allocations(scope, payload["allocations"]) do
      attrs =
        payload
        |> Map.take(~w(date mode reference amount tds_amount notes))
        |> Map.put("customer_id", customer_id)
        |> Map.put("allocations", allocations)

      tagged(Receipts.create_receipt(scope, attrs), "receipt")
    end
  end

  @vendor_fields ~w(name gstin pan state address phone email payment_terms_days)

  defp perform(scope, "vendor.create", payload, _op) do
    tagged(Purchases.create_vendor(scope, Map.take(payload, @vendor_fields)), "vendor")
  end

  defp perform(scope, "vendor.update", payload, op) do
    with {:ok, vendor} <- target(scope, Vendor, payload, "vendor"),
         :ok <- unchanged_since(vendor, op, "vendor") do
      tagged(Purchases.update_vendor(scope, vendor, Map.take(payload, @vendor_fields)), "vendor")
    end
  end

  defp perform(scope, "bill.create", payload, _op) do
    with {:ok, vendor_id} <- reference(scope, payload, "vendor", "vendor", true),
         {:ok, lines} <- bill_lines(payload["lines"]) do
      attrs =
        payload
        |> Map.take(~w(bill_no bill_date due_date notes reverse_charge itc_eligible))
        |> Map.put("vendor_id", vendor_id)
        |> Map.put("lines", lines)

      tagged(Purchases.create_bill(scope, attrs), "bill")
    end
  end

  defp perform(scope, "payment.create", payload, _op) do
    with {:ok, vendor_id} <- reference(scope, payload, "vendor", "vendor", true),
         {:ok, allocations} <- bill_allocations(scope, payload["allocations"]) do
      attrs =
        payload
        |> Map.take(~w(date mode reference amount tds_amount notes))
        |> Map.put("vendor_id", vendor_id)
        |> Map.put("allocations", allocations)

      tagged(Purchases.create_payment(scope, attrs), "vendor_payment")
    end
  end

  defp tagged({:ok, record}, type), do: {:ok, type, record}
  defp tagged(error, _type), do: error

  # The record an update is for: named by its id when it was already on the
  # server, or by the operation that created it offline.
  defp target(scope, schema, payload, type) do
    with {:ok, id} when not is_nil(id) <- reference(scope, payload, nil, type, false),
         %{} = record <- Repo.get(schema, id) do
      {:ok, record}
    else
      {:ok, nil} -> {:error, :not_found}
      nil -> {:error, :not_found}
      other -> other
    end
  end

  defp unchanged_since(record, op, type) do
    base = parse_time(op["base_updated_at"])

    cond do
      op["force"] == true -> :ok
      is_nil(base) -> :ok
      DateTime.compare(record.updated_at, base) == :gt -> {:conflict, type, record}
      true -> :ok
    end
  end

  # `<key>_id` names a record already on the server; `<key>_ref` names the
  # operation that created one offline — looked up among this user's own
  # operations only, so one user can never reach another's offline records.
  # With `key` nil the payload's own `id` / `ref` are read.
  defp reference(%Scope{user: user}, payload, key, type, optional?) do
    {id_key, ref_key} = if key, do: {key <> "_id", key <> "_ref"}, else: {"id", "ref"}

    case {payload[id_key], payload[ref_key]} do
      {id, _} when is_integer(id) ->
        {:ok, id}

      {id, _} when is_binary(id) and id != "" ->
        case Integer.parse(id) do
          {n, ""} -> {:ok, n}
          _ -> {:error, :not_found}
        end

      {_, ref} when is_binary(ref) and ref != "" ->
        with {:ok, op_id} <- Ecto.UUID.cast(ref),
             %Op{record_type: ^type, record_id: id} <-
               Repo.get_by(Op, user_id: user.id, op_id: op_id, status: "applied") do
          {:ok, id}
        else
          _ -> {:waiting, "the #{type} it names was not saved — fix that first"}
        end

      _ ->
        if optional?, do: {:ok, nil}, else: {:error, :not_found}
    end
  end

  defp invoice_lines(scope, lines) when is_list(lines) do
    Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, acc} ->
      case reference(scope, line, "item", "item", false) do
        {:ok, item_id} ->
          {:cont, {:ok, [line_attrs(line, item_id) | acc]}}

        {:error, :not_found} ->
          {:halt, {:error, :line_without_item}}

        other ->
          {:halt, other}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      other -> other
    end
  end

  defp invoice_lines(_scope, _lines), do: {:error, :no_lines}

  # A line keeps the rate and GST rate the user typed; one left blank takes the
  # item's, as the online invoice form does.
  defp line_attrs(line, item_id) do
    item = Repo.get(Item, item_id)

    line
    |> Map.take(~w(qty rate tax_rate discount))
    |> Map.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.put_new_lazy("rate", fn -> item && item.rate end)
    |> Map.put_new_lazy("tax_rate", fn -> item && item.tax_rate end)
    |> Map.put("item_id", item_id)
  end

  # A bill line names an expense category (and optionally an item) already on
  # the server; categories are not created offline.
  defp bill_lines(lines) when is_list(lines) and lines != [] do
    {:ok,
     Enum.map(lines, fn line ->
       Map.take(line, ~w(category_id item_id description hsn_sac qty rate tax_rate))
     end)}
  end

  defp bill_lines(_lines), do: {:error, :no_lines}

  defp bill_allocations(_scope, nil), do: {:ok, []}

  defp bill_allocations(scope, list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn alloc, {:ok, acc} ->
      case reference(scope, alloc, "bill", "bill", false) do
        {:ok, bill_id} ->
          {:cont, {:ok, [%{"purchase_bill_id" => bill_id, "amount" => alloc["amount"]} | acc]}}

        {:error, :not_found} ->
          {:halt, {:error, :allocation_without_bill}}

        other ->
          {:halt, other}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      other -> other
    end
  end

  defp bill_allocations(_scope, _list), do: {:error, :bad_allocations}

  defp allocations(_scope, nil), do: {:ok, []}

  defp allocations(scope, list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn alloc, {:ok, acc} ->
      case reference(scope, alloc, "invoice", "invoice", false) do
        {:ok, invoice_id} ->
          {:cont, {:ok, [%{"invoice_id" => invoice_id, "amount" => alloc["amount"]} | acc]}}

        {:error, :not_found} ->
          {:halt, {:error, :allocation_without_invoice}}

        other ->
          {:halt, other}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      other -> other
    end
  end

  defp allocations(_scope, _list), do: {:error, :bad_allocations}

  defp parse_time(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} ->
        DateTime.truncate(dt, :second)

      {:error, _} ->
        case NaiveDateTime.from_iso8601(value) do
          {:ok, naive} -> naive |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second)
          _ -> nil
        end
    end
  end

  defp parse_time(_value), do: nil

  ## Results

  defp render_stored(%Op{record_type: type, record_id: id})
       when is_binary(type) and is_integer(id) do
    case load(type, id) do
      nil -> nil
      record -> render(type, record)
    end
  end

  defp render_stored(_op), do: nil

  defp load("customer", id), do: Repo.get(Customer, id)
  defp load("item", id), do: Repo.get(Item, id)
  defp load("invoice", id), do: Repo.get(Invoice, id)
  defp load("receipt", id), do: Repo.get(Receipt, id)
  defp load("vendor", id), do: Repo.get(Vendor, id)
  defp load("bill", id), do: Repo.get(PurchaseBill, id)
  defp load("vendor_payment", id), do: Repo.get(VendorPayment, id)

  defp render("customer", %Customer{} = c), do: render_customer(c)
  defp render("item", %Item{} = i), do: render_item(i)

  defp render("invoice", %Invoice{id: id}) do
    invoice =
      Invoice
      |> Sales.with_credit_totals()
      |> preload([:customer, lines: ^from(l in InvoiceLine, preload: :item, order_by: l.id)])
      |> Repo.get!(id)

    received = Receipts.received_by_invoice([id]) |> Map.get(id, Decimal.new(0))
    render_invoice({invoice, Receipts.outstanding(invoice, received)})
  end

  defp render("vendor", %Vendor{} = v), do: render_vendor(v)

  defp render("bill", %PurchaseBill{id: id}) do
    id |> Purchases.get_bill!() |> Repo.preload(lines: :category) |> render_bill()
  end

  defp render("vendor_payment", %VendorPayment{id: id}) do
    VendorPayment |> preload([:vendor, :allocations]) |> Repo.get!(id) |> render_vendor_payment()
  end

  defp render("receipt", %Receipt{id: id}) do
    Receipt |> preload([:customer, :allocations]) |> Repo.get!(id) |> render_receipt()
  end

  @messages %{
    forbidden: "Your role does not allow this.",
    period_locked:
      "That date is in a locked period. Ask the owner, or use a date after the lock.",
    not_found: "The record it changes is no longer on the server.",
    invalid_date: "The date could not be read.",
    no_lines: "An invoice needs at least one line.",
    line_without_item: "Every line must name an item.",
    allocation_without_invoice: "Every allocation must name an invoice.",
    allocation_without_bill: "Every allocation must name a bill.",
    duplicate_bill: "This vendor's bill number is already recorded for this financial year.",
    bad_allocations: "The allocations could not be read."
  }

  defp errors(%Ecto.Changeset{} = changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r/%{(\w+)}/, message, fn _whole, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end

  defp errors(reason) when is_atom(reason),
    do: %{base: [Map.get(@messages, reason, "Not accepted (#{reason}).")]}

  defp errors(reason) when is_binary(reason), do: %{base: [reason]}
  defp errors(_reason), do: %{base: ["Not accepted."]}
end
