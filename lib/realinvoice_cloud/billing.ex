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
  alias RealinvoiceCloud.Billing.FinancialYear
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

    attrs =
      Map.take(
        attrs,
        ~w(date customer_id payment_type due_date reference_no notes reverse_charge lines)
      )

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

    hsn_by_item = hsn_by_item(lines)

    priced =
      Enum.zip(lines, totals.lines)
      |> Enum.map(fn {line, amounts} ->
        item_id = Map.get(line, :item_id) || Map.get(line, "item_id")

        amounts
        |> Map.take([:qty, :rate, :tax_rate, :discount, :line_total])
        |> Map.merge(Map.take(line, [:id]))
        |> Map.put(:item_id, item_id)
        |> Map.put(:hsn_sac, line_hsn(line, hsn_by_item, item_id))
      end)

    attrs
    |> Map.merge(
      Map.new(
        Map.take(totals, [:subtotal, :cgst, :sgst, :igst, :round_off, :grand_total]),
        fn {k, v} -> {to_string(k), v} end
      )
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
    hsn_by_item = hsn_by_item(lines)

    priced_lines =
      lines
      |> Enum.zip(totals.lines)
      |> Enum.map(fn {line, priced} ->
        item_id = Map.get(line, :item_id) || Map.get(line, "item_id")

        %{
          item_id: item_id,
          # Copied from the item now, so re-classifying it later never
          # rewrites this invoice.
          hsn_sac: line_hsn(line, hsn_by_item, item_id),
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
        round_off: totals.round_off,
        grand_total: totals.grand_total,
        reverse_charge: truthy?(Map.get(attrs, "reverse_charge")),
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

  # HSN codes for the items a set of lines refers to, in one query.
  defp hsn_by_item(lines) do
    ids =
      lines
      |> Enum.map(&(Map.get(&1, :item_id) || Map.get(&1, "item_id")))
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    Item
    |> where([i], i.id in ^ids)
    |> select([i], {i.id, i.hsn_sac})
    |> Repo.all()
    |> Map.new(fn {id, hsn} -> {to_string(id), hsn} end)
  rescue
    # An id the form sent that is not an integer: no HSN to find, and the
    # changeset will report the bad item itself.
    Ecto.Query.CastError -> %{}
  end

  # A line already carrying a code keeps it; otherwise the item's is copied.
  defp line_hsn(line, hsn_by_item, item_id) do
    case Map.get(line, :hsn_sac) || Map.get(line, "hsn_sac") do
      code when is_binary(code) and code != "" -> code
      _none -> Map.get(hsn_by_item, to_string(item_id))
    end
  end

  defp truthy?(value), do: value in [true, "true", "on", "1"]

  defp taken_number?(changeset) do
    Enum.any?(changeset.errors, fn {field, _} -> field in [:invoice_no, :store_node_id] end)
  end

  @doc """
  The next invoice number in a desk's own series, e.g. `RI/26-27/0004`.

  Per desk and per **financial year** (April–March): Rule 46(b) of the CGST
  Rules asks for a consecutive serial number of at most 16 characters, unique
  for a financial year — so the series restarts at 0001 every 1 April, not
  every 1 January. Only numbers already in that year's series are considered,
  so a desk that synced a differently shaped number (or the older
  calendar-year `RI-2026-0001` series) cannot derail the count.
  """
  def next_invoice_no(store_node_id, date \\ Date.utc_today()) do
    prefix = "RI/#{FinancialYear.label(date)}/"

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
  A changeset for the customer form — the office's stricter checks, so a
  mistyped GSTIN check digit shows while typing rather than on save.
  """
  def change_customer(customer \\ %Customer{}, attrs \\ %{}) do
    Customer.office_changeset(customer, attrs)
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
    |> Customer.office_changeset(attrs)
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
    |> Customer.office_changeset(attrs)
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
    |> require_hsn()
    |> Repo.insert()
  end

  # Rule 46 requires the HSN/SAC on a tax invoice, so the office cannot add an
  # item it would then be unable to bill lawfully. A desk's items are the
  # desk's, and are not held to it here.
  defp require_hsn(%Ecto.Changeset{} = changeset) do
    if Ecto.Changeset.get_field(changeset, :store_node_id) == @cloud_desk do
      Ecto.Changeset.validate_required(changeset, [:hsn_sac],
        message: "is required on a tax invoice"
      )
    else
      changeset
    end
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
    |> require_hsn()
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

  @dashboard_ranges [:today, :d7, :d30, :d90, :fy]

  @doc """
  The periods the dashboard can be viewed over.
  """
  def dashboard_ranges, do: @dashboard_ranges

  @doc """
  The first and last day of a dashboard period ending `today`.

  `:fy` runs from 1 April — the Indian financial year — not 1 January.
  """
  def dashboard_period(range, today \\ Date.utc_today())
  def dashboard_period(:today, today), do: {today, today}
  def dashboard_period(:d7, today), do: {Date.add(today, -6), today}
  def dashboard_period(:d30, today), do: {Date.add(today, -29), today}
  def dashboard_period(:d90, today), do: {Date.add(today, -89), today}
  def dashboard_period(:fy, today), do: {FinancialYear.start_of(today), today}

  @doc """
  Everything the analytics dashboard draws, for one period.

  Every revenue figure is **net of credit notes**, each credit counted on its
  own date (see `dashboard_metrics/1`), with the gross and credited parts kept
  alongside. The previous period of the same length comes back too, so the
  page can say whether things are up or down.

  The daily series covers at least the last 14 days even when the period is a
  single day, so "Today" still has a trend to sit against.
  """
  def dashboard_analytics(range \\ :d30, today \\ Date.utc_today())
      when range in @dashboard_ranges do
    {from, to} = dashboard_period(range, today)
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
      Invoice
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
      Invoice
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
      Invoice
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
      Invoice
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
      Invoice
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
      |> where([_l, i], i.date >= ^from and i.date <= ^to)
      |> group_by([l], l.item_id)
      |> select([l], {l.item_id, %{gross: sum(l.line_total), count: count(l.id)}})
      |> Repo.all()
      |> Map.new()

    credited =
      RealinvoiceCloud.Billing.CreditNoteLine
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

  defp revenue_by_node(date), do: revenue_by_node(date, date)

  defp revenue_by_node(from, to) do
    gross =
      Invoice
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
