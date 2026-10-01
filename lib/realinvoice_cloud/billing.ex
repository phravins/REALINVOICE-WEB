defmodule RealinvoiceCloud.Billing do
  @moduledoc """
  Reading and writing the billing data synced up from the desktop app.

  Most rows here belong to a billing desk: they arrive through the ingest API,
  the desk is the authority on them, and the back office reports on them without
  recomputing desk amounts. Ingest remains append-only. Staff can correct an
  invoice's header locally and delete invoices without credit notes; its desk
  figures are never recalculated. Unused customers and items can be deleted.

  ## Documents the back office raises itself

  The office can also raise its own invoices and keep its own customer records.
  Those are not desk rows and must never be confused with them, so they carry
  their own desk id — `cloud_desk/0`, "CLOUD". Three things follow:

    * **Numbering can never collide.** `invoice_no` is unique *per desk*, so a
      cloud series and a desk's series are independent by construction.
    * **Provenance is visible.** The Node column on any list says where a
      document came from; nothing has to be inferred from a null.
    * **The cloud computes only its own figures.** `create_manual_invoice/1`
      totals its lines through `RealinvoiceCloud.Billing.Gst`. A desk's figures
      are still never recomputed.

  Editing a *synced* customer is allowed but is a local override: that desk owns
  the record and the next sync of it wins. `owned_by_desk?/1` is what the UI
  warns on.

  ## Live updates

  `create_invoice/1` broadcasts on the `"billing:invoices"` topic, and
  `subscribe/0` joins it. The invoice list subscribes on mount, so once ingest
  starts writing invoices through this function they will appear in an open
  browser without a refresh. Nothing broadcasts in production yet — the path is
  exercised by the tests in `test/realinvoice_cloud/billing_test.exs` and
  `test/realinvoice_cloud_web/live/invoice_live_test.exs`.
  """

  import Ecto.Query, warn: false

  alias Ecto.Multi
  alias Phoenix.PubSub
  alias RealinvoiceCloud.Billing.CreditNote
  alias RealinvoiceCloud.Billing.Customer
  alias RealinvoiceCloud.Billing.Gst
  alias RealinvoiceCloud.Billing.Invoice
  alias RealinvoiceCloud.Billing.InvoiceLine
  alias RealinvoiceCloud.Billing.Item
  alias RealinvoiceCloud.Repo

  @topic "billing:invoices"

  # The desk id every document raised in the back office is filed under. A real
  # value rather than a null: invoice numbering, the Node filter and the
  # dashboard's per-desk breakdown all key off this column, and each of them
  # would need a special case for "no desk".
  @cloud_desk "CLOUD"

  @doc """
  The desk id documents raised in the back office are filed under.
  """
  def cloud_desk, do: @cloud_desk

  @doc """
  Whether a record belongs to a billing desk rather than to the back office.

  A desk-owned record can be edited here, but the desk that owns it wins on its
  next sync, so the UI says so before anyone types.
  """
  def owned_by_desk?(%Customer{store_node_id: @cloud_desk}), do: false
  def owned_by_desk?(%Customer{}), do: true
  def owned_by_desk?(%Invoice{store_node_id: @cloud_desk}), do: false
  def owned_by_desk?(%Invoice{}), do: true
  def owned_by_desk?(%Item{store_node_id: @cloud_desk}), do: false
  def owned_by_desk?(%Item{}), do: true

  @doc """
  Subscribes the calling process to invoice activity.

  Messages arrive as `{:invoice_created, %Invoice{}}`,
  `{:invoice_updated, %Invoice{}}`, `{:invoice_deleted, %Invoice{}}` or
  `{:credit_note_created, %CreditNote{}}`.
  """
  def subscribe do
    PubSub.subscribe(RealinvoiceCloud.PubSub, @topic)
  end

  defp broadcast(message) do
    PubSub.broadcast(RealinvoiceCloud.PubSub, @topic, message)
  end

  ## Invoices

  @doc """
  Lists invoices, newest first, with their customer preloaded.

  Accepts the same filters the list page exposes:

    * `:from`, `:to` — inclusive invoice date bounds (`Date` or ISO string)
    * `:node` — a `store_node_id`
    * `:q` — free text matched against invoice number or customer name

  Blank values are ignored, so a filter form can pass its params straight in.
  """
  def list_invoices(filters \\ %{}) do
    Invoice
    |> with_credit_totals()
    |> filter_invoices(filters)
    |> order_by([i], desc: i.date, desc: i.id)
    |> preload(:customer)
    |> Repo.all()
  end

  # One left join to a grouped subquery, so a list of invoices knows what has
  # been credited against each without a query per row.
  defp with_credit_totals(query) do
    credits =
      from c in CreditNote,
        group_by: c.original_invoice_id,
        select: %{
          original_invoice_id: c.original_invoice_id,
          count: count(c.id),
          total: sum(c.grand_total)
        }

    from i in query,
      left_join: c in subquery(credits),
      on: c.original_invoice_id == i.id,
      as: :credits,
      select_merge: %{
        credit_note_count: coalesce(c.count, 0),
        credited_total: coalesce(c.total, 0)
      }
  end

  @doc """
  Fetches one invoice with its customer, lines and each line's item preloaded.

  Raises `Ecto.NoResultsError` if there is no such invoice.
  """
  def get_invoice!(id) do
    credit_notes =
      from c in CreditNote,
        order_by: [desc: c.date, desc: c.id],
        preload: [lines: ^from(l in RealinvoiceCloud.Billing.CreditNoteLine, preload: :item)]

    Invoice
    |> with_credit_totals()
    |> preload([
      :customer,
      lines: ^from(l in InvoiceLine, preload: :item),
      credit_notes: ^credit_notes
    ])
    |> Repo.get!(id)
  end

  @doc """
  What an invoice is worth once the credit notes against it are taken off.
  """
  def net_total(%Invoice{} = invoice) do
    Decimal.sub(invoice.grand_total, to_decimal(invoice.credited_total))
  end

  @doc """
  How much has been credited against this invoice, as a decimal.
  """
  def credited_total(%Invoice{} = invoice), do: to_decimal(invoice.credited_total)

  @doc """
  Whether anything has been credited against this invoice.
  """
  def credited?(%Invoice{credit_note_count: count}) when is_integer(count), do: count > 0
  def credited?(%Invoice{}), do: false

  @doc """
  Inserts an invoice and its lines, then announces it on the invoice topic.

  This is the function the ingest API will call once it exists, which is why the
  broadcast lives here rather than in a controller.
  """
  def create_invoice(attrs) do
    %Invoice{}
    |> Invoice.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, invoice} ->
        invoice = get_invoice!(invoice.id)
        broadcast({:invoice_created, invoice})
        {:ok, invoice}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Corrects an invoice without changing its number, desk or sync identity.

  Desk-issued and credited invoices allow header corrections only; their
  charged lines and amounts remain intact. Uncredited CLOUD invoices can also
  be repriced from edited lines. The decision uses the current locked record.
  """
  def update_invoice(%Invoice{id: id}, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    attrs = Map.take(attrs, ~w(date customer_id payment_type due_date reference_no notes lines))

    result =
      Repo.transaction(fn ->
        invoice =
          Repo.one!(from i in Invoice, where: i.id == ^id, lock: "FOR UPDATE")
          |> Repo.preload(:lines)

        credited = Repo.exists?(from c in CreditNote, where: c.original_invoice_id == ^id)

        attrs =
          if owned_by_desk?(invoice) or credited do
            Map.delete(attrs, "lines")
          else
            price_invoice_changes(invoice, attrs)
          end

        case invoice |> Invoice.changeset(attrs) |> Repo.update() do
          {:ok, saved} -> saved
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    case result do
      {:ok, invoice} ->
        invoice = get_invoice!(invoice.id)
        broadcast({:invoice_updated, invoice})
        {:ok, invoice}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp price_invoice_changes(invoice, attrs) do
    lines = Map.get(attrs, "lines", invoice.lines)
    customer = fetch_customer(Map.get(attrs, "customer_id", invoice.customer_id))
    totals = Gst.totals(lines, customer && customer.place_of_supply)

    priced =
      Enum.zip(lines, totals.lines)
      |> Enum.map(fn {line, amounts} ->
        amounts
        |> Map.take([:qty, :rate, :tax_rate, :discount, :line_total])
        |> Map.merge(Map.take(line, [:id]))
        |> Map.put(:item_id, Map.get(line, :item_id) || Map.get(line, "item_id"))
      end)

    attrs
    |> Map.merge(
      Map.new(Map.take(totals, [:subtotal, :cgst, :sgst, :igst, :grand_total]), fn {k, v} ->
        {to_string(k), v}
      end)
    )
    |> Map.put("lines", priced)
  end

  @doc "Deletes an invoice and its lines, unless credit notes refer to it."
  def delete_invoice(%Invoice{} = invoice) do
    invoice
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.no_assoc_constraint(:credit_notes)
    |> Repo.delete(stale_error_field: :id)
    |> case do
      {:ok, deleted} ->
        broadcast({:invoice_deleted, deleted})
        {:ok, deleted}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  def delete_invoice(id), do: delete_by_id(Invoice, id, &delete_invoice/1)

  @doc """
  Raises an invoice in the back office, under the cloud desk.

  The caller supplies the customer, date, payment type and lines; everything
  else is this function's job:

    * the **number** is allocated from the cloud desk's own series, inside the
      same transaction that inserts the invoice, so two people saving at once
      cannot be handed the same one — the unique index is the referee and the
      loser retries
    * the **totals** are computed from the lines by
      `RealinvoiceCloud.Billing.Gst`, using the customer's place of supply to
      decide CGST + SGST or IGST
    * `created_by` is whoever was signed in, so the document says who raised it

  Returns `{:ok, invoice}` or `{:error, changeset}`, and broadcasts like any
  other new invoice so open screens pick it up.
  """
  def create_manual_invoice(attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    case parse_date(Map.get(attrs, "date")) do
      {:ok, date} -> build_manual_invoice(attrs, date)
      _invalid -> {:error, invalid_date(attrs)}
    end
  end

  # The form hands dates over as ISO strings; a caller in Elixir has a Date.
  defp parse_date(nil), do: {:ok, Date.utc_today()}
  defp parse_date(""), do: {:ok, Date.utc_today()}
  defp parse_date(%Date{} = date), do: {:ok, date}
  defp parse_date(value) when is_binary(value), do: Date.from_iso8601(value)
  defp parse_date(_other), do: :error

  # A date we cannot read is reported as a date problem rather than silently
  # becoming today — the number a document is filed under depends on it.
  defp invalid_date(attrs) do
    %Invoice{}
    |> Invoice.changeset(Map.delete(attrs, "date"))
    |> Ecto.Changeset.add_error(:date, "is invalid")
  end

  defp build_manual_invoice(attrs, date) do
    lines = Map.get(attrs, "lines", [])
    customer = fetch_customer(Map.get(attrs, "customer_id"))

    totals = Gst.totals(lines, customer && customer.place_of_supply)

    priced_lines =
      lines
      |> Enum.zip(totals.lines)
      |> Enum.map(fn {line, priced} ->
        %{
          item_id: Map.get(line, :item_id) || Map.get(line, "item_id"),
          qty: priced.qty,
          rate: priced.rate,
          tax_rate: priced.tax_rate,
          discount: priced.discount,
          line_total: priced.line_total
        }
      end)

    insert_manual_invoice(
      %{
        date: date,
        customer_id: customer && customer.id,
        payment_type: Map.get(attrs, "payment_type"),
        created_by: Map.get(attrs, "created_by"),
        due_date: blank_to_nil(Map.get(attrs, "due_date")),
        reference_no: blank_to_nil(Map.get(attrs, "reference_no")),
        notes: blank_to_nil(Map.get(attrs, "notes")),
        store_node_id: @cloud_desk,
        subtotal: totals.subtotal,
        cgst: totals.cgst,
        sgst: totals.sgst,
        igst: totals.igst,
        grand_total: totals.grand_total,
        lines: priced_lines
      },
      2
    )
  end

  # The number is read and used inside one transaction, and a collision is
  # simply retried: cheaper than locking the table, and correct either way
  # because the unique index is what actually decides.
  defp insert_manual_invoice(attrs, attempts_left) do
    result =
      Repo.transaction(fn ->
        attrs
        |> Map.put(:invoice_no, next_invoice_no(@cloud_desk, attrs.date))
        |> then(&Invoice.changeset(%Invoice{}, &1))
        |> Repo.insert()
      end)

    case result do
      {:ok, {:ok, invoice}} ->
        invoice = get_invoice!(invoice.id)
        broadcast({:invoice_created, invoice})
        {:ok, invoice}

      {:ok, {:error, changeset}} ->
        if attempts_left > 1 and taken_number?(changeset) do
          insert_manual_invoice(attrs, attempts_left - 1)
        else
          {:error, changeset}
        end
    end
  end

  defp taken_number?(changeset) do
    Enum.any?(changeset.errors, fn {field, _} -> field in [:invoice_no, :store_node_id] end)
  end

  @doc """
  The next invoice number in a desk's own series, e.g. `RI-2026-0004`.

  Per desk and per year: each desk numbers its own invoices and they all start
  again at 0001. Only numbers already in that year's series are considered, so a
  desk that synced a differently shaped number cannot derail the count.
  """
  def next_invoice_no(store_node_id, date \\ Date.utc_today()) do
    prefix = "RI-#{date.year}-"

    last =
      Invoice
      |> where([i], i.store_node_id == ^store_node_id and like(i.invoice_no, ^(prefix <> "%")))
      |> select([i], max(i.invoice_no))
      |> Repo.one()

    next =
      case last && Integer.parse(String.trim_leading(last, prefix)) do
        {number, _rest} -> number + 1
        _no_series_yet -> 1
      end

    prefix <> String.pad_leading(to_string(next), 4, "0")
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value

  defp fetch_customer(nil), do: nil
  defp fetch_customer(""), do: nil
  defp fetch_customer(%Customer{} = customer), do: customer
  defp fetch_customer(id), do: Repo.get(Customer, id)

  @doc """
  Reports whether an invoice would appear in a list built with these filters.

  The invoice list uses this to decide whether a broadcast invoice belongs in
  the rows currently on screen, so a filtered view does not suddenly show a row
  that does not match it.
  """
  def matches_filters?(%Invoice{} = invoice, filters) do
    Invoice
    |> with_credit_totals()
    |> where([i], i.id == ^invoice.id)
    |> filter_invoices(filters)
    |> Repo.exists?()
  end

  defp filter_invoices(query, filters) do
    Enum.reduce(filters, query, fn
      {_key, value}, query when value in [nil, ""] ->
        query

      {key, value}, query when key in [:from, "from"] ->
        case to_date(value) do
          {:ok, date} -> where(query, [i], i.date >= ^date)
          :error -> query
        end

      {key, value}, query when key in [:to, "to"] ->
        case to_date(value) do
          {:ok, date} -> where(query, [i], i.date <= ^date)
          :error -> query
        end

      {key, value}, query when key in [:node, "node"] ->
        where(query, [i], i.store_node_id == ^value)

      {key, "credited"}, query when key in [:credited, "credited"] ->
        where(query, [credits: c], not is_nil(c.original_invoice_id))

      {key, "uncredited"}, query when key in [:credited, "credited"] ->
        where(query, [credits: c], is_nil(c.original_invoice_id))

      {key, value}, query when key in [:q, "q"] ->
        pattern = "%#{escape_like(value)}%"

        query
        |> join(:left, [i], c in assoc(i, :customer), as: :search_customer)
        |> where(
          [i, search_customer: c],
          ilike(i.invoice_no, ^pattern) or ilike(c.name, ^pattern)
        )

      _other, query ->
        query
    end)
  end

  ## Credit notes

  @doc """
  Fetches one credit note with its invoice, lines and each line's item.
  """
  def get_credit_note!(id) do
    CreditNote
    |> preload([
      :original_invoice,
      lines: ^from(l in RealinvoiceCloud.Billing.CreditNoteLine, preload: :item)
    ])
    |> Repo.get!(id)
  end

  @doc """
  Inserts a credit note and its lines, then announces it.

  Broadcast because a credit note changes what an invoice is worth and what the
  day's revenue is, so any screen showing either has to hear about it.
  """
  def create_credit_note(attrs) do
    %CreditNote{}
    |> CreditNote.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, credit_note} ->
        credit_note = get_credit_note!(credit_note.id)
        broadcast({:credit_note_created, credit_note})
        {:ok, credit_note}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  The credit notes raised against an invoice, newest first.
  """
  def list_credit_notes_for_invoice(invoice_id) do
    CreditNote
    |> where([c], c.original_invoice_id == ^invoice_id)
    |> order_by([c], desc: c.date, desc: c.id)
    |> preload(lines: ^from(l in RealinvoiceCloud.Billing.CreditNoteLine, preload: :item))
    |> Repo.all()
  end

  ## Customers

  @doc """
  Lists customers by name.

  Accepts `:q` (matched against name, GSTIN or mobile) and `:node`.
  """
  def list_customers(filters \\ %{}) do
    Customer
    |> filter_customers(filters)
    |> order_by([c], asc: c.name)
    |> Repo.all()
  end

  defp filter_customers(query, filters) do
    Enum.reduce(filters, query, fn
      {_key, value}, query when value in [nil, ""] ->
        query

      {key, value}, query when key in [:node, "node"] ->
        where(query, [c], c.store_node_id == ^value)

      {key, value}, query when key in [:q, "q"] ->
        pattern = "%#{escape_like(value)}%"

        where(
          query,
          [c],
          ilike(c.name, ^pattern) or ilike(c.gstin, ^pattern) or ilike(c.mobile, ^pattern)
        )

      _other, query ->
        query
    end)
  end

  @doc """
  One customer, with the invoices raised against them (newest first).
  """
  def get_customer!(id) do
    Repo.get!(Customer, id)
  end

  @doc """
  The invoices billed to a customer, newest first, net of any credits.
  """
  def list_invoices_for_customer(customer_id) do
    Invoice
    |> where([i], i.customer_id == ^customer_id)
    |> with_credit_totals()
    |> order_by([i], desc: i.date, desc: i.id)
    |> Repo.all()
  end

  @doc """
  A changeset for the customer form.
  """
  def change_customer(customer \\ %Customer{}, attrs \\ %{}) do
    Customer.changeset(customer, attrs)
  end

  @doc """
  Records a customer in the back office, under the cloud desk.

  The desk id is not the caller's to choose: a record typed here belongs to the
  office, and saying so is what keeps it distinguishable from a desk's own.
  """
  def create_customer(attrs, created_by \\ nil) do
    attrs =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.put("store_node_id", @cloud_desk)
      |> Map.put("created_by", created_by)

    %Customer{}
    |> Customer.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a customer record.

  Allowed for a desk-owned record too, but that is a local override and the
  desk wins on its next sync — see `owned_by_desk?/1`. The desk id itself is
  never changed: it is where the record came from, not a preference.
  """
  def update_customer(%Customer{} = customer, attrs) do
    attrs =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.drop(["store_node_id", "created_by"])

    customer
    |> Customer.changeset(attrs)
    |> Repo.update()
  end

  @doc "Deletes an unused customer. Existing invoices keep their customer."
  def delete_customer(%Customer{} = customer) do
    customer
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.no_assoc_constraint(:invoices)
    |> Repo.delete(stale_error_field: :id)
  end

  def delete_customer(id), do: delete_by_id(Customer, id, &delete_customer/1)

  ## Items

  @doc """
  Lists catalogue items by code.

  Accepts `:q` (matched against code or description) and `:node`.
  """
  def list_items(filters \\ %{}) do
    Item
    |> filter_items(filters)
    |> order_by([i], asc: i.item_code)
    |> Repo.all()
  end

  defp filter_items(query, filters) do
    Enum.reduce(filters, query, fn
      {_key, value}, query when value in [nil, ""] ->
        query

      {key, value}, query when key in [:node, "node"] ->
        where(query, [i], i.store_node_id == ^value)

      {key, value}, query when key in [:q, "q"] ->
        pattern = "%#{escape_like(value)}%"
        where(query, [i], ilike(i.item_code, ^pattern) or ilike(i.description, ^pattern))

      _other, query ->
        query
    end)
  end

  @doc """
  One catalogue item.
  """
  def get_item!(id), do: Repo.get!(Item, id)

  @doc """
  A changeset for the item form.
  """
  def change_item(item \\ %Item{}, attrs \\ %{}), do: Item.changeset(item, attrs)

  @doc """
  Adds an item to the office's own catalogue, under the cloud desk.

  The desk id is not the caller's to choose, for the same reason as
  `create_customer/2`: an item typed here belongs to the office. Item codes are
  unique per desk, so the office's codes can never collide with a till's.
  """
  def create_item(attrs) do
    attrs =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.put("store_node_id", @cloud_desk)

    %Item{}
    |> Item.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Corrects an item. A desk-owned item can be corrected too, but the desk wins on
  its next sync of it (`owned_by_desk?/1`). The desk id never changes, and a
  line already invoiced keeps the rate it was charged at — lines copy the rate.
  """
  def update_item(%Item{} = item, attrs) do
    attrs =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.delete("store_node_id")

    item
    |> Item.changeset(attrs)
    |> Repo.update()
  end

  @doc "Deletes an unused item. Invoice and credit-note lines retain their items."
  def delete_item(%Item{} = item) do
    item
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.foreign_key_constraint(:id, name: :invoice_lines_item_id_fkey)
    |> Ecto.Changeset.foreign_key_constraint(:id, name: :credit_note_lines_item_id_fkey)
    |> Repo.delete(stale_error_field: :id)
  end

  def delete_item(id), do: delete_by_id(Item, id, &delete_item/1)

  defp delete_by_id(schema, id, delete) do
    case Repo.get(schema, id) do
      nil -> {:error, :not_found}
      record -> delete.(record)
    end
  end

  ## A person's own work, for their profile

  @doc """
  What one person has done in the back office, by the email recorded on what
  they created. Billed figures are net of credit notes raised against those
  invoices — the same rule as every other revenue figure here.
  """
  def profile_stats(email, today \\ Date.utc_today()) when is_binary(email) do
    month_start = Date.beginning_of_month(today)

    mine =
      Invoice
      |> where([i], i.created_by == ^email)
      |> with_credit_totals()
      |> Repo.all()

    this_month =
      Enum.filter(mine, fn invoice ->
        Date.compare(invoice.date, month_start) != :lt and
          Date.compare(invoice.date, today) != :gt
      end)

    %{
      invoice_count: length(mine),
      billed_all_time: sum_net(mine),
      billed_this_month: sum_net(this_month),
      invoices_this_month: length(this_month),
      customer_count: Repo.aggregate(where(Customer, [c], c.created_by == ^email), :count)
    }
  end

  defp sum_net(invoices) do
    Enum.reduce(invoices, Decimal.new("0.00"), &Decimal.add(&2, net_total(&1)))
  end

  @doc """
  The newest invoices and customers this person created, merged and newest
  first. Each entry is `{:invoice, invoice}` or `{:customer, customer}`.
  """
  def recent_activity(email, limit \\ 8) when is_binary(email) do
    invoices =
      Invoice
      |> where([i], i.created_by == ^email)
      |> with_credit_totals()
      |> order_by([i], desc: i.inserted_at, desc: i.id)
      |> limit(^limit)
      |> preload(:customer)
      |> Repo.all()
      |> Enum.map(&{:invoice, &1})

    customers =
      Customer
      |> where([c], c.created_by == ^email)
      |> order_by([c], desc: c.inserted_at, desc: c.id)
      |> limit(^limit)
      |> Repo.all()
      |> Enum.map(&{:customer, &1})

    (invoices ++ customers)
    |> Enum.sort_by(fn {_kind, record} -> record.inserted_at end, {:desc, DateTime})
    |> Enum.take(limit)
  end

  ## Lookup and upsert by the desk's client id

  @doc """
  Finds a row previously ingested from this node under this client id, or `nil`.

  This is what makes ingest idempotent: a retried batch finds what it already
  wrote instead of writing it again.

  Scoped to the node on purpose. A client id is generated by a desk and is only
  unique within it — two desks can hand out the same id for unrelated rows, and
  looking one up globally would let one desk's retry resolve to another desk's
  record.
  """
  def get_by_client_id(type, node_id, client_id)

  def get_by_client_id(:customer, node_id, client_id),
    do: Repo.get_by(Customer, node_id: node_id, client_id: client_id)

  def get_by_client_id(:item, node_id, client_id),
    do: Repo.get_by(Item, node_id: node_id, client_id: client_id)

  def get_by_client_id(:invoice, node_id, client_id),
    do: Repo.get_by(Invoice, node_id: node_id, client_id: client_id)

  def get_by_client_id(:invoice_line, node_id, client_id),
    do: Repo.get_by(InvoiceLine, node_id: node_id, client_id: client_id)

  def get_by_client_id(:credit_note, node_id, client_id),
    do: Repo.get_by(CreditNote, node_id: node_id, client_id: client_id)

  def get_by_client_id(:credit_note_line, node_id, client_id),
    do:
      Repo.get_by(RealinvoiceCloud.Billing.CreditNoteLine,
        node_id: node_id,
        client_id: client_id
      )

  @doc """
  Inserts a customer, or updates the one already stored under this client id.

  Last write wins: a desk that edits a customer and re-syncs replaces what is
  here. That is the right default while the desk is the only place this data is
  editable.
  """
  def upsert_customer(nil, attrs), do: %Customer{} |> Customer.changeset(attrs) |> Repo.insert()

  def upsert_customer(%Customer{} = customer, attrs),
    do: customer |> Customer.changeset(attrs) |> Repo.update()

  @doc """
  Inserts a catalogue item, or updates the one already stored under this client id.
  """
  def upsert_item(nil, attrs), do: %Item{} |> Item.changeset(attrs) |> Repo.insert()

  def upsert_item(%Item{} = item, attrs), do: item |> Item.changeset(attrs) |> Repo.update()

  ## Billing desks

  @doc """
  Lists the distinct `store_node_id` values that have sent invoices.

  This is what populates the node filter — the back office learns which desks
  exist from the data they send, not from a configured list.
  """
  def list_store_nodes do
    Invoice
    |> select([i], i.store_node_id)
    |> distinct(true)
    |> order_by([i], asc: i.store_node_id)
    |> Repo.all()
  end

  ## Dashboard

  @doc """
  The headline numbers for the dashboard, as of `date` (defaults to today).

  Revenue is **net of credit notes**. Each figure carries its gross and credited
  parts too, so a screen can show what was billed and what was given back rather
  than only the difference.

  A credit note counts against its own date, not its original invoice's: it
  reduces the day it was issued, which is how the desk's books treat it and what
  keeps last month's reported takings from changing after the fact.
  """
  def dashboard_metrics(date \\ Date.utc_today()) do
    month_start = Date.beginning_of_month(date)

    %{
      date: date,
      today: totals_between(date, date),
      month: totals_between(month_start, date),
      by_node: revenue_by_node(date),
      last_invoice_at: last_invoice_date()
    }
  end

  defp totals_between(from, to) do
    gross =
      Invoice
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

  defp revenue_by_node(date) do
    gross =
      Invoice
      |> where([i], i.date == ^date)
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
      |> where([c], c.date == ^date)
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
    Invoice
    |> select([i], max(i.date))
    |> Repo.one()
  end

  ## Bulk insert, used by the seeds

  @doc """
  Inserts a customer, raising on invalid data.
  """
  def create_customer!(attrs) do
    %Customer{} |> Customer.changeset(attrs) |> Repo.insert!()
  end

  @doc """
  Inserts a catalogue item, raising on invalid data.
  """
  def create_item!(attrs) do
    %Item{} |> Item.changeset(attrs) |> Repo.insert!()
  end

  @doc """
  Deletes every billing record, in foreign-key-safe order.

  Only used to rebuild the sample data (`RESEED=1 mix run priv/repo/seeds.exs`);
  it leaves staff accounts alone.
  """
  def delete_all_billing_data! do
    Multi.new()
    |> Multi.delete_all(:credit_note_lines, RealinvoiceCloud.Billing.CreditNoteLine)
    |> Multi.delete_all(:credit_notes, CreditNote)
    |> Multi.delete_all(:invoice_lines, InvoiceLine)
    |> Multi.delete_all(:invoices, Invoice)
    |> Multi.delete_all(:items, Item)
    |> Multi.delete_all(:customers, Customer)
    |> Repo.transaction()
  end

  @doc """
  Whether any invoice has been recorded yet.
  """
  def any_invoices? do
    Repo.exists?(Invoice)
  end

  # An empty SUM() comes back as a plain 0, and a virtual field is whatever the
  # query put there.
  defp to_decimal(nil), do: Decimal.new("0.00")
  defp to_decimal(%Decimal{} = value), do: value
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp to_date(%Date{} = date), do: {:ok, date}
  defp to_date(value) when is_binary(value), do: Date.from_iso8601(value)
  defp to_date(_value), do: :error

  # `%` and `_` are wildcards in LIKE, and `\` escapes them. A customer
  # searching for "100%" should not match every row.
  defp escape_like(value) do
    value
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
