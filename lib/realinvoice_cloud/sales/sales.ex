defmodule RealinvoiceCloud.Sales do
  @moduledoc """
  Sales: customers, sales invoices and credit notes.

  Most rows arrive from billing desks through ingest; the desk is the authority
  on them and the back office never recomputes their figures. The office also
  raises its own invoices and keeps its own customers, filed under the desk id
  `cloud_desk/0` ("CLOUD"), so numbering never collides and provenance is
  always visible.

  Every office write takes a `%Scope{}`: it is authorised against
  `RealinvoiceCloud.Accounts.Permissions`, refused in a locked period
  (`RealinvoiceCloud.Company.ensure_open/1`), and audited in the same
  transaction. A tax invoice is cancelled, never deleted.

  Changes are broadcast on `"billing:invoices"` (`subscribe/0`) so open
  screens update live.
  """

  import Ecto.Query, warn: false

  alias Ecto.Multi
  alias Phoenix.PubSub
  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Connectivity.Journal
  alias RealinvoiceCloud.Gst.Tax
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales.CreditNote
  alias RealinvoiceCloud.Sales.Customer
  alias RealinvoiceCloud.Sales.Invoice
  alias RealinvoiceCloud.Sales.InvoiceLine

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

  A desk-owned record can be edited here. With two-way sync the later edit wins
  and the correction reaches every desk; a v1 desk's next sync replaces it. The
  UI says so before anyone types.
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

  @doc false
  def broadcast_receipt(receipt), do: broadcast({:receipt_saved, receipt})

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
  @doc false
  def with_credit_totals(query) do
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
        preload: [lines: ^from(l in RealinvoiceCloud.Sales.CreditNoteLine, preload: :item)]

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
  Inserts a desk invoice and its lines (from ingest), then announces it so
  open screens update. A date inside a locked period is accepted but flagged.

  `sync` carries the invoice's two-way sync identity (`uid`, `updated_at_ms`,
  `origin_node`) when a desk sent one; they are never cast from attrs.
  """
  def create_invoice(attrs, sync \\ []) do
    Invoice
    |> struct(Keyword.take(sync, [:uid, :updated_at_ms, :origin_node]))
    |> Invoice.changeset(attrs)
    |> flag_locked_period()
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

  # A desk's invoice is accepted even into a locked period (it was already
  # issued at the till) but flagged, so the accountant sees it arrived late.
  defp flag_locked_period(changeset) do
    case Ecto.Changeset.get_field(changeset, :date) do
      %Date{} = date ->
        Ecto.Changeset.put_change(changeset, :posted_after_lock, Company.locked?(date))

      _ ->
        changeset
    end
  end

  @doc """
  Corrects an invoice without changing its number, desk or sync identity.

  Desk-issued and credited invoices allow header corrections only; their
  charged lines and amounts remain intact. Uncredited CLOUD invoices can also
  be repriced from edited lines. The decision uses the current locked record.
  """
  def update_invoice(%Scope{} = scope, %Invoice{id: id}, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    attrs =
      Map.take(
        attrs,
        ~w(date customer_id payment_type due_date reference_no notes reverse_charge lines)
      )

    with :ok <- Permissions.authorize(scope, :manage_sales) do
      result =
        Repo.transaction(fn ->
          invoice =
            Repo.one!(from i in Invoice, where: i.id == ^id, lock: "FOR UPDATE")
            |> Repo.preload(:lines)

          new_date =
            case parse_date(Map.get(attrs, "date", invoice.date)) do
              {:ok, date} -> date
              _invalid -> invoice.date
            end

          with :ok <- ensure_issued(invoice),
               :ok <- Company.ensure_open([invoice.date, new_date]) do
            credited = Repo.exists?(from c in CreditNote, where: c.original_invoice_id == ^id)

            attrs =
              if owned_by_desk?(invoice) or credited do
                Map.delete(attrs, "lines")
              else
                price_invoice_changes(invoice, attrs)
              end

            changeset = Invoice.changeset(invoice, attrs)

            case Repo.update(changeset) do
              {:ok, saved} ->
                Audit.record!(scope, "invoice.update", saved,
                  summary: "Edited #{saved.invoice_no}",
                  changes: Audit.diff(changeset)
                )

                saved

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end)

      case result do
        {:ok, invoice} ->
          invoice = get_invoice!(invoice.id)
          broadcast({:invoice_updated, invoice})
          {:ok, invoice}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp ensure_issued(%Invoice{status: "cancelled"}), do: {:error, :cancelled}
  defp ensure_issued(%Invoice{}), do: :ok

  defp price_invoice_changes(invoice, attrs) do
    lines = Map.get(attrs, "lines", invoice.lines)
    customer = fetch_customer(Map.get(attrs, "customer_id", invoice.customer_id))
    totals = Tax.totals(lines, customer && customer.place_of_supply)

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

  @doc """
  Cancels an invoice, the office's own or a billing desk's. A tax invoice is
  never deleted: its number stays used, it drops out of every revenue figure,
  and it is counted as cancelled in GSTR-1 table 13. A desk invoice cancelled
  here is reported back to its desk on the next pull
  (`Connectivity.Outbound`, `invoice_status`); ingest is append-only, so the
  desk re-sending it never undoes the cancellation.

  Owner only. Refused for one with credit notes against it (reverse those
  through the credit note), for one that receipts have settled (cancel the
  receipt first), and in a locked period.
  """
  def cancel_invoice(%Scope{} = scope, %Invoice{} = invoice, reason) do
    reason = blank_to_nil(reason)

    cond do
      Permissions.authorize(scope, :cancel_invoice) != :ok ->
        {:error, :forbidden}

      invoice.status == "cancelled" ->
        {:error, :cancelled}

      credited?(invoice) or
          Repo.exists?(from c in CreditNote, where: c.original_invoice_id == ^invoice.id) ->
        {:error, :credited}

      RealinvoiceCloud.Sales.Receipts.received_by_invoice([invoice.id]) != %{} ->
        {:error, :has_receipts}

      is_nil(reason) ->
        {:error, :reason_required}

      Company.ensure_open(invoice.date) != :ok ->
        {:error, :period_locked}

      true ->
        Repo.transact(fn ->
          with {:ok, saved} <-
                 invoice
                 |> Ecto.Changeset.change(
                   status: "cancelled",
                   cancelled_at: DateTime.utc_now(:second),
                   cancel_reason: String.slice(reason, 0, 255)
                 )
                 |> Repo.update() do
            Audit.record!(scope, "invoice.cancel", saved,
              summary: "Cancelled #{saved.invoice_no}: #{saved.cancel_reason}"
            )

            # The desk that issued it is told, and only that desk.
            if saved.node_id do
              Journal.record!("invoice_cancellations", saved.uid, audience: saved.node_id)
            end

            {:ok, saved}
          end
        end)
        |> case do
          {:ok, saved} ->
            saved = get_invoice!(saved.id)
            broadcast({:invoice_updated, saved})
            {:ok, saved}

          error ->
            error
        end
    end
  end

  @doc "Whether an invoice has been cancelled."
  def cancelled?(%Invoice{status: status}), do: status == "cancelled"

  @doc """
  Raises an invoice in the back office, under the cloud desk.

  The caller supplies the customer, date, payment type and lines; everything
  else is this function's job:

    * the **number** is allocated from the cloud desk's own series, inside the
      same transaction that inserts the invoice, so two people saving at once
      cannot be handed the same one — the unique index is the referee and the
      loser retries
    * the **totals** are computed from the lines by
      `RealinvoiceCloud.Gst.Tax`, using the customer's place of supply to
      decide CGST + SGST or IGST
    * `created_by` is whoever was signed in, so the document says who raised it

  Returns `{:ok, invoice}` or `{:error, changeset}`, and broadcasts like any
  other new invoice so open screens pick it up.
  """
  def create_manual_invoice(%Scope{} = scope, attrs) do
    attrs =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.put("created_by", scope.user.email)

    with :ok <- Permissions.authorize(scope, :manage_sales) do
      case parse_date(Map.get(attrs, "date")) do
        {:ok, date} ->
          with :ok <- Company.ensure_open(date), do: build_manual_invoice(scope, attrs, date)

        _invalid ->
          {:error, invalid_date(attrs)}
      end
    end
  end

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

  defp build_manual_invoice(scope, attrs, date) do
    lines = Map.get(attrs, "lines", [])
    customer = fetch_customer(Map.get(attrs, "customer_id"))

    totals = Tax.totals(lines, customer && customer.place_of_supply)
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
      scope,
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
  defp insert_manual_invoice(scope, attrs, attempts_left) do
    result =
      Repo.transaction(fn ->
        attrs
        |> Map.put(:invoice_no, next_invoice_no(@cloud_desk, attrs.date))
        |> then(&Invoice.changeset(%Invoice{}, &1))
        |> Repo.insert()
        |> case do
          {:ok, invoice} ->
            Audit.record!(scope, "invoice.create", invoice,
              summary: "Raised #{invoice.invoice_no} for #{money_string(invoice.grand_total)}"
            )

            {:ok, invoice}

          error ->
            error
        end
      end)

    case result do
      {:ok, {:ok, invoice}} ->
        invoice = get_invoice!(invoice.id)
        broadcast({:invoice_created, invoice})
        {:ok, invoice}

      {:ok, {:error, changeset}} ->
        if attempts_left > 1 and taken_number?(changeset) do
          insert_manual_invoice(scope, attrs, attempts_left - 1)
        else
          {:error, changeset}
        end
    end
  end

  defp money_string(%Decimal{} = amount), do: "Rs " <> Decimal.to_string(amount, :normal)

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
    Company.next_number(
      "sales_invoice",
      date,
      where(Invoice, [i], i.store_node_id == ^store_node_id),
      :invoice_no
    )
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
      lines: ^from(l in RealinvoiceCloud.Sales.CreditNoteLine, preload: :item)
    ])
    |> Repo.get!(id)
  end

  @doc """
  Inserts a credit note and its lines, then announces it.

  Broadcast because a credit note changes what an invoice is worth and what the
  day's revenue is, so any screen showing either has to hear about it.
  """
  def create_credit_note(attrs, sync \\ []) do
    CreditNote
    |> struct(Keyword.take(sync, [:uid, :updated_at_ms, :origin_node]))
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
    |> preload(lines: ^from(l in RealinvoiceCloud.Sales.CreditNoteLine, preload: :item))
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
  def create_customer(%Scope{} = scope, attrs) do
    attrs =
      attrs
      |> office_attrs()
      |> Map.put("store_node_id", @cloud_desk)
      |> Map.put("created_by", scope.user.email)

    with :ok <- Permissions.authorize(scope, :manage_sales) do
      Repo.transact(fn ->
        with {:ok, customer} <-
               %Customer{}
               |> Customer.office_changeset(attrs)
               |> Journal.stamp_office()
               |> Repo.insert() do
          Audit.record!(scope, "customer.create", customer, summary: "Added #{customer.name}")
          Journal.record!("customers", customer.uid)
          {:ok, customer}
        end
      end)
    end
  end

  @doc """
  Updates a customer record.

  Allowed for a desk-owned record too; the edit is journaled for the desks and
  the later stamp wins — see `owned_by_desk?/1`. The desk id itself is
  never changed: it is where the record came from, not a preference.
  """
  def update_customer(%Scope{} = scope, %Customer{} = customer, attrs) do
    attrs =
      attrs
      |> office_attrs()
      |> Map.drop(["store_node_id", "created_by"])

    with :ok <- Permissions.authorize(scope, :manage_sales) do
      changeset = Customer.office_changeset(customer, attrs)

      Repo.transact(fn ->
        with {:ok, saved} <- changeset |> Journal.stamp_office() |> Repo.update() do
          Audit.record!(scope, "customer.update", saved,
            summary: "Edited #{saved.name}",
            changes: Audit.diff(changeset)
          )

          Journal.record!("customers", saved.uid)

          {:ok, saved}
        end
      end)
    end
  end

  @doc """
  What a back-office form may set on a customer or item: the attrs with string
  keys, less `id`, `node_id` and `client_id`.

  The changesets cast `node_id` and `client_id` because ingest needs them, but
  they are a desk's sync identity: set from a form they would let someone attach
  an office record to a desk's client id (so the desk's next sync overwrites it)
  or detach a desk's record (so its next sync duplicates it). Only
  `RealinvoiceCloud.Connectivity.Ingest` sets them.
  """
  def office_attrs(attrs) do
    attrs
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
    |> Map.drop(["id", "node_id", "client_id"])
  end

  @doc """
  Deletes a customer nothing has been billed to. Owner only; a customer with
  invoices or receipts is kept, because those documents name them.
  """
  def delete_customer(%Scope{} = scope, %Customer{} = customer) do
    with :ok <- Permissions.authorize(scope, :delete_records) do
      Repo.transact(fn ->
        with {:ok, deleted} <-
               customer
               |> Ecto.Changeset.change()
               |> Ecto.Changeset.no_assoc_constraint(:invoices)
               |> Ecto.Changeset.foreign_key_constraint(:id, name: :receipts_customer_id_fkey)
               |> Repo.delete(stale_error_field: :id) do
          Audit.record!(scope, "customer.delete", deleted, summary: "Deleted #{deleted.name}")

          Journal.tombstone!(
            "customers",
            deleted.uid,
            {Journal.now_ms(), Journal.office()},
            "deleted in the office"
          )

          {:ok, deleted}
        end
      end)
    end
  end

  def delete_customer(scope, id), do: delete_by_id(Customer, id, &delete_customer(scope, &1))

  defp delete_by_id(schema, id, delete) do
    case Repo.get(schema, id) do
      nil -> {:error, :not_found}
      record -> delete.(record)
    end
  end

  ## Duplicate customers

  @doc """
  Customers that share a mobile number, grouped — the records two billing desks
  (or a desk and the office) each made for what is probably one person.

  Compared on the last ten digits, so "+91 98400 11111" and "9840011111" are
  the same number. Each record carries how many invoices and receipts name it,
  so the person merging can see which one is in use. Largest groups first.
  """
  def duplicate_customer_groups do
    receipt_counts =
      from r in RealinvoiceCloud.Sales.Receipt,
        group_by: r.customer_id,
        select: %{customer_id: r.customer_id, n: count(r.id)}

    invoice_counts =
      from i in Invoice,
        group_by: i.customer_id,
        select: %{customer_id: i.customer_id, n: count(i.id)}

    Customer
    |> where([c], not is_nil(c.mobile) and c.mobile != "")
    |> join(:left, [c], ic in subquery(invoice_counts), on: ic.customer_id == c.id)
    |> join(:left, [c], rc in subquery(receipt_counts), on: rc.customer_id == c.id)
    |> select([c, ic, rc], {c, coalesce(ic.n, 0), coalesce(rc.n, 0)})
    |> order_by([c], asc: c.id)
    |> Repo.all()
    |> Enum.group_by(fn {c, _, _} -> mobile_key(c.mobile) end)
    |> Enum.filter(fn {key, records} -> key != "" and length(records) > 1 end)
    |> Enum.map(fn {key, records} ->
      %{
        mobile: key,
        customers:
          Enum.map(records, fn {c, invoices, receipts} ->
            %{customer: c, invoices: invoices, receipts: receipts}
          end)
      }
    end)
    |> Enum.sort_by(&{-length(&1.customers), &1.mobile})
  end

  @doc "How many groups of possible duplicates there are."
  def duplicate_customer_count, do: length(duplicate_customer_groups())

  @doc false
  def mobile_key(nil), do: ""

  def mobile_key(mobile) do
    mobile |> String.replace(~r/\D/, "") |> String.slice(-10, 10)
  end

  @doc """
  Merges `loser` into `survivor`: one customer, kept, carrying the other's
  invoices and receipts. Owner only, audited.

    * Every invoice and receipt that named the loser names the survivor.
    * Blank fields on the survivor (GSTIN, PAN, address, email, credit days)
      are filled from the loser; nothing the survivor already says is changed.
    * The loser's uid becomes an alias of the survivor, so a billing desk that
      still names it lands its bills on the survivor
      (`RealinvoiceCloud.Connectivity.DeskIngest`).
    * The loser is deleted and the deletion journaled, and the survivor
      journaled, so every desk drops one and holds the other (a desk keeps a
      record its own bills point at, and adopts the survivor's identity for it).

  Refused when either document set has anything dated in a locked period —
  moving a locked document to another customer is editing it.
  """
  def merge_customers(%Scope{} = scope, %Customer{} = survivor, %Customer{} = loser) do
    loser_dates =
      Repo.all(from i in Invoice, where: i.customer_id == ^loser.id, select: i.date) ++
        Repo.all(
          from r in RealinvoiceCloud.Sales.Receipt,
            where: r.customer_id == ^loser.id,
            select: r.date
        )

    cond do
      Permissions.authorize(scope, :delete_records) != :ok ->
        {:error, :forbidden}

      survivor.id == loser.id ->
        {:error, :same_customer}

      Company.ensure_open(loser_dates) != :ok ->
        {:error, :period_locked}

      true ->
        Repo.transact(fn ->
          {invoices, _} =
            Repo.update_all(from(i in Invoice, where: i.customer_id == ^loser.id),
              set: [customer_id: survivor.id]
            )

          {receipts, _} =
            Repo.update_all(
              from(r in RealinvoiceCloud.Sales.Receipt, where: r.customer_id == ^loser.id),
              set: [customer_id: survivor.id]
            )

          filled =
            ~w(gstin pan address email credit_days place_of_supply)a
            |> Enum.filter(&(blank?(Map.get(survivor, &1)) and not blank?(Map.get(loser, &1))))
            |> Map.new(&{&1, Map.get(loser, &1)})

          # A desk that holds both customers under one mobile number has already
          # made them one record (one uid an alias of the other), so the tombstone
          # and the kept record land on the same row there. The kept record must
          # be the later of the two, or the tombstone wins: the desk would delete
          # the customer the owner chose to keep, or keep it and lose every later
          # office edit. Both also beat any stamp a desk gave either customer,
          # since a desk's clock may run up to five minutes ahead of this one.
          deleted_at =
            Enum.max([Journal.now_ms(), loser.updated_at_ms + 1, survivor.updated_at_ms + 1])

          with {:ok, kept} <-
                 survivor
                 |> Ecto.Changeset.change(filled)
                 |> Ecto.Changeset.change(
                   updated_at_ms: deleted_at + 1,
                   origin_node: Journal.office()
                 )
                 |> Repo.update(),
               {:ok, _alias} <-
                 Repo.insert(%RealinvoiceCloud.Sales.CustomerAlias{
                   old_uid: loser.uid,
                   old_name: loser.name,
                   customer_id: kept.id
                 }),
               # Anything that already pointed at the loser's uid points at the survivor.
               {_, _} <-
                 Repo.update_all(
                   from(a in RealinvoiceCloud.Sales.CustomerAlias,
                     where: a.customer_id == ^loser.id
                   ),
                   set: [customer_id: kept.id]
                 ),
               {:ok, _deleted} <- Repo.delete(loser) do
            Journal.tombstone!(
              "customers",
              loser.uid,
              {deleted_at, Journal.office()},
              "merged into #{kept.name}"
            )

            Journal.record!("customers", kept.uid)

            Audit.record!(scope, "customer.merge", kept,
              summary:
                "Merged #{loser.name} into #{kept.name}: #{invoices} invoices, #{receipts} receipts moved",
              changes: %{merged_uid: loser.uid, filled: Map.keys(filled)}
            )

            {:ok, kept}
          end
        end)
    end
  end

  @doc """
  The customer a uid stands for now: the customer with that uid, or the one a
  merged-away record with that uid was merged into. `nil` when neither.
  """
  def customer_for_uid(uid) do
    Repo.get_by(Customer, uid: uid) ||
      Repo.one(
        from a in RealinvoiceCloud.Sales.CustomerAlias,
          join: c in assoc(a, :customer),
          where: a.old_uid == ^uid,
          select: c
      )
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(_), do: false

  ## A person's own work, for their profile

  @doc """
  What one person has done in the back office, by the email recorded on what
  they created. Billed figures are net of credit notes raised against those
  invoices — the same rule as every other revenue figure here.

  Only the office's own records count. `created_by` on a synced row is whatever
  the desk sent, so matching on it alone would let a desk put words in a staff
  member's mouth.
  """
  def profile_stats(email, today \\ Date.utc_today()) when is_binary(email) do
    month_start = Date.beginning_of_month(today)

    mine =
      Invoice
      |> where(
        [i],
        i.created_by == ^email and i.status == "issued" and i.store_node_id == @cloud_desk
      )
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
      customer_count:
        Customer
        |> where([c], c.created_by == ^email and c.store_node_id == @cloud_desk)
        |> Repo.aggregate(:count)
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
      |> where([i], i.created_by == ^email and i.store_node_id == @cloud_desk)
      |> with_credit_totals()
      |> order_by([i], desc: i.inserted_at, desc: i.id)
      |> limit(^limit)
      |> preload(:customer)
      |> Repo.all()
      |> Enum.map(&{:invoice, &1})

    customers =
      Customer
      |> where([c], c.created_by == ^email and c.store_node_id == @cloud_desk)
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
      Repo.get_by(RealinvoiceCloud.Sales.CreditNoteLine,
        node_id: node_id,
        client_id: client_id
      )

  @doc """
  Inserts a customer, or updates the one already stored under this client id.

  Last write wins: a desk that edits a customer and re-syncs replaces what is
  here. `stamp` (`{updated_at_ms, origin_node}`) is the two-way sync clock the
  write carries — see `RealinvoiceCloud.Connectivity.Merge`.
  """
  def upsert_customer(customer, attrs, stamp \\ nil)

  def upsert_customer(nil, attrs, stamp),
    do: %Customer{} |> Customer.changeset(attrs) |> Journal.put_stamp(stamp) |> Repo.insert()

  def upsert_customer(%Customer{} = customer, attrs, stamp),
    do: customer |> Customer.changeset(attrs) |> Journal.put_stamp(stamp) |> Repo.update()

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

  ## Bulk insert, used by the seeds

  @doc """
  Inserts a customer, raising on invalid data.
  """
  def create_customer!(attrs) do
    %Customer{} |> Customer.changeset(attrs) |> Repo.insert!()
  end

  @doc """
  Deletes every sales and purchase record, in foreign-key-safe order.

  Only used to rebuild the sample data (`RESEED=1 mix run priv/repo/seeds.exs`);
  it leaves staff accounts, the company profile and the audit trail alone.
  """
  def delete_all_billing_data! do
    Multi.new()
    |> Multi.delete_all(:receipt_allocations, RealinvoiceCloud.Sales.ReceiptAllocation)
    |> Multi.delete_all(:receipts, RealinvoiceCloud.Sales.Receipt)
    |> Multi.delete_all(:payment_allocations, RealinvoiceCloud.Purchases.PaymentAllocation)
    |> Multi.delete_all(:vendor_payments, RealinvoiceCloud.Purchases.VendorPayment)
    |> Multi.delete_all(:attachments, RealinvoiceCloud.Documents.Attachment)
    |> Multi.delete_all(:purchase_bill_lines, RealinvoiceCloud.Purchases.PurchaseBillLine)
    |> Multi.delete_all(:purchase_bills, RealinvoiceCloud.Purchases.PurchaseBill)
    |> Multi.delete_all(:vendors, RealinvoiceCloud.Purchases.Vendor)
    |> Multi.delete_all(:credit_note_lines, RealinvoiceCloud.Sales.CreditNoteLine)
    |> Multi.delete_all(:credit_notes, CreditNote)
    |> Multi.delete_all(:invoice_lines, InvoiceLine)
    |> Multi.delete_all(:invoices, Invoice)
    |> Multi.delete_all(:items, Item)
    |> Multi.delete_all(:customers, Customer)
    |> Multi.delete_all(:sync_inbox, RealinvoiceCloud.Connectivity.InboxRow)
    |> Multi.delete_all(:sync_raw_rows, RealinvoiceCloud.Connectivity.RawRow)
    |> Multi.delete_all(:sync_tombstones, RealinvoiceCloud.Connectivity.Tombstone)
    |> Multi.delete_all(:sync_changes, RealinvoiceCloud.Connectivity.Change)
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
