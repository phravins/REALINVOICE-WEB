defmodule RealinvoiceCloud.Connectivity.DeskIngest do
  @moduledoc """
  Ingest of a batch in the desktop app's own push format (`POST /api/sync/v2`).

  The desktop sends its change queue as it stands:

      %{
        "node_id" => "POS-01",
        "sent_at" => "2026-12-08T10:15:00+05:30",
        "rows" => [
          %{"id" => 41, "table_name" => "customers", "row_id" => 7, "op" => "insert",
            "recorded_at" => "2026-12-08 10:14:58", "payload" => %{"uid" => "…", …}},
          …
        ]
      }

  `id` is the desk's queue id, unique per desk; `row_id` is the row's id in the
  desk's own database; `payload` is the whole row, including its global `uid`.

  ## Rules

    * **The desk is whoever authenticated.** The body's `node_id` is ignored,
      the origin of every stamp is the authenticated desk's name, and no foreign
      key is ever taken from the payload: parents are found by `*_uid`, or by
      the desk's local id through this desk's own earlier rows in the inbox.
    * **Idempotent.** A queue id already received is reported as a duplicate
      and nothing changes. A row this server already holds is merged by
      `RealinvoiceCloud.Connectivity.Merge`, the same rule the desktop applies.
    * **Customers and items are the shared catalogue.** The later stamp wins,
      and an accepted change is journaled for every other desk to pull. A
      stamp is never accepted from further than five minutes in the future, so
      a desk with a wrong clock cannot win every future edit.
    * **Invoices and credit notes are ledger rows: append-only.** The desk
      queues a document's header and its lines as separate rows, which may land
      in different batches, so they wait in the inbox as `pending` until the
      lines add up to the header's taxable value, then are stored as one unit.
      The desk's GST figures are stored as sent, never recomputed.
    * **Tables this server does not model yet** (payments, stock, purchases,
      quotations, price lists) are kept as sent in `sync_raw_rows`, and the
      catalogue-class ones relayed to the other desks.
    * **A row fails on its own.** Each row is its own transaction, and a
      refused row is reported (and kept in the inbox with the reason) without
      failing the batch: the desktop resends a whole batch on any non-2xx, so a
      single bad row must never block everything queued behind it.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Connectivity.{InboxRow, Journal, Merge, Node, RawRow}
  alias RealinvoiceCloud.Gst.States
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales

  alias RealinvoiceCloud.Sales.{
    CreditNote,
    CreditNoteLine,
    Customer,
    Invoice,
    InvoiceLine
  }

  @max_rows 500
  @max_skew_ms 5 * 60_000
  # The desktop records local time; India is the only zone it is sold in.
  @default_offset_s 5 * 3600 + 30 * 60

  @catalogue %{"customers" => Customer, "items" => Item}
  @documents %{
    "invoices" => Invoice,
    "invoice_lines" => InvoiceLine,
    "credit_notes" => CreditNote,
    "credit_note_lines" => CreditNoteLine
  }
  @raw ~w(payments stock_movements purchases purchase_lines quotations quotation_lines
          price_lists item_prices)
  @ops ~w(insert update delete)

  @doc "The desk tables this endpoint accepts."
  def tables, do: Map.keys(@catalogue) ++ Map.keys(@documents) ++ @raw

  @doc """
  Processes one batch from an authenticated desk.

  Returns `{:ok, results}`, one `%{id, table_name, status, detail}` per row, or
  `{:error, reason}` for a body that is not a batch at all.
  """
  def push(%Node{} = node, %{"rows" => rows} = body) when is_list(rows) do
    if length(rows) > @max_rows do
      {:error, "a batch may carry at most #{@max_rows} rows"}
    else
      ctx = %{node: node, offset_s: sent_at_offset(body["sent_at"]), now_ms: Journal.now_ms()}
      results = Enum.map(rows, &push_row(ctx, &1))
      materialise(node)
      {:ok, refresh_pending(node, results)}
    end
  end

  def push(%Node{}, _body), do: {:error, "rows must be a list"}

  ## One row

  defp push_row(ctx, row) do
    with {:ok, r} <- parse(ctx, row) do
      case Repo.get_by(InboxRow, node_id: ctx.node.id, queue_id: r.queue_id) do
        %InboxRow{status: status} ->
          result(r, "duplicate", "already received (#{status})")

        nil ->
          {status, detail} = apply_row(ctx.node, r)
          store_inbox(ctx.node, r, status, detail)
          result(r, status, detail)
      end
    else
      {:error, queue_id, table, reason} ->
        %{id: queue_id, table_name: table, status: "refused", detail: reason}
    end
  end

  defp parse(ctx, row) when is_map(row) do
    queue_id = int(row["id"])
    table = if is_binary(row["table_name"]), do: row["table_name"]
    row_id = int(row["row_id"])
    op = row["op"]
    payload = row["payload"]

    cond do
      is_nil(queue_id) ->
        {:error, nil, table, "id (the desk's queue id) must be an integer"}

      table not in tables() ->
        {:error, queue_id, table, "table_name is not a table this server keeps"}

      is_nil(row_id) ->
        {:error, queue_id, table, "row_id must be an integer"}

      op not in @ops ->
        {:error, queue_id, table, "op must be one of: #{Enum.join(@ops, ", ")}"}

      not is_map(payload) ->
        {:error, queue_id, table, "payload must be an object"}

      true ->
        uid = uid_of(row, payload) || derived_uid(ctx.node, table, row_id)

        {:ok,
         %{
           queue_id: queue_id,
           table: table,
           row_id: row_id,
           op: op,
           uid: uid,
           payload: payload |> Map.drop(["id"]) |> Map.put("uid", uid),
           stamp: {stamp_ms(ctx, row, payload), ctx.node.name}
         }}
    end
  end

  defp parse(_ctx, _row), do: {:error, nil, nil, "each row must be an object"}

  # The uid travels inside the payload (the desktop's trigger fills it); a
  # desk that predates two-way sync has none, so one is derived from what
  # identifies the row on that desk — stable across retries.
  defp uid_of(row, payload) do
    Enum.find_value([payload["uid"], row["uid"]], fn value ->
      case Ecto.UUID.cast(value) do
        {:ok, uid} -> uid
        :error -> nil
      end
    end)
  end

  defp derived_uid(%Node{id: node_id}, table, row_id) do
    <<a::48, _::4, b::12, _::2, c::62, _::binary>> =
      :crypto.hash(:sha256, "realinvoice-desk-row:#{node_id}:#{table}:#{row_id}")

    Ecto.UUID.load!(<<a::48, 5::4, b::12, 2::2, c::62>>)
  end

  # The desk's own stamp when it sends one, else when it recorded the change
  # (local time, at the offset its sent_at carries). Never further ahead than
  # the skew allowance: a stamp from the future would win every later edit.
  defp stamp_ms(ctx, row, payload) do
    sent =
      Enum.find_value([row["updated_at_ms"], payload["updated_at_ms"]], fn
        ms when is_integer(ms) and ms > 0 -> ms
        _ -> nil
      end)

    ms = sent || recorded_ms(row["recorded_at"], ctx.offset_s) || ctx.now_ms
    min(ms, ctx.now_ms + @max_skew_ms)
  end

  defp recorded_ms(value, offset_s) when is_binary(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, naive} ->
        naive
        |> DateTime.from_naive!("Etc/UTC")
        |> DateTime.to_unix(:millisecond)
        |> Kernel.-(offset_s * 1000)

      {:error, _} ->
        nil
    end
  end

  defp recorded_ms(_value, _offset_s), do: nil

  defp sent_at_offset(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, _dt, offset} -> offset
      {:error, _} -> @default_offset_s
    end
  end

  defp sent_at_offset(_value), do: @default_offset_s

  defp apply_row(node, %{table: table} = r) do
    cond do
      Map.has_key?(@catalogue, table) -> apply_catalogue(node, r)
      Map.has_key?(@documents, table) -> stage_document(r)
      true -> apply_raw(node, r)
    end
  end

  defp store_inbox(node, r, status, detail) do
    Repo.insert!(
      %InboxRow{
        node_id: node.id,
        queue_id: r.queue_id,
        table_name: r.table,
        row_id: r.row_id,
        uid: r.uid,
        op: r.op,
        updated_at_ms: elem(r.stamp, 0),
        payload: r.payload,
        status: status,
        detail: truncate(detail)
      },
      on_conflict: :nothing,
      conflict_target: [:node_id, :queue_id]
    )
  end

  defp result(r, status, detail),
    do: %{id: r.queue_id, table_name: r.table, status: status, detail: detail}

  ## Catalogue: customers and items

  defp apply_catalogue(node, r) do
    schema = Map.fetch!(@catalogue, r.table)
    existing = Repo.get_by(schema, uid: r.uid)

    case existing == nil && merged_into(r) do
      %Customer{} = kept ->
        # The owner merged this record into another. A desk still sending it is
        # behind: never bring it back; its bills already land on the kept one.
        {"kept", truncate("merged in the office into #{kept.name}")}

      _ ->
        merge_catalogue(node, r, schema, existing)
    end
  end

  defp merged_into(%{table: "customers", uid: uid}) do
    case Sales.customer_for_uid(uid) do
      %Customer{uid: ^uid} -> nil
      other -> other
    end
  end

  defp merged_into(_r), do: nil

  defp merge_catalogue(node, r, schema, existing) do
    local = Journal.local_stamp(r.table, existing || r.uid)

    case Merge.decide(r.table, local, r.stamp, r.op) do
      :keep -> {"kept", "a newer version is held here"}
      :already_have -> {"duplicate", nil}
      {:refuse, why} -> {"refused", why}
      :accept when r.op == "delete" -> delete_catalogue(node, r, existing)
      :accept -> upsert_catalogue(node, r, schema, existing)
    end
  end

  defp upsert_catalogue(node, r, schema, existing) do
    attrs = desk_attrs(r.table, r.payload)

    Repo.transact(fn ->
      saved =
        case existing do
          nil ->
            Journal.clear_tombstone!(r.table, r.uid)

            # A new row is this desk's: it carries the desk's identity. The
            # desk cannot choose another desk's, because none of it is read
            # from the payload.
            schema
            |> struct(uid: r.uid)
            |> schema.changeset(
              Map.merge(attrs, %{
                "store_node_id" => node.name,
                "node_id" => node.id,
                "client_id" => Integer.to_string(r.row_id)
              })
            )
            |> Journal.put_stamp(r.stamp)
            |> Repo.insert()

          record ->
            # Someone else's row edited at this desk (the catalogue is shared):
            # the fields change, the ownership does not.
            record
            |> schema.changeset(attrs)
            |> Journal.put_stamp(r.stamp)
            |> Repo.update()
        end

      with {:ok, record} <- saved do
        Journal.record!(r.table, record.uid, origin: node)
        {:ok, record}
      end
    end)
    |> case do
      {:ok, _record} -> {"applied", nil}
      {:error, changeset} -> {"refused", errors_text(changeset)}
    end
  end

  defp delete_catalogue(node, r, existing) do
    Repo.transact(fn ->
      deleted =
        case existing do
          nil -> {:ok, nil}
          record -> record |> delete_changeset() |> Repo.delete(stale_error_field: :id)
        end

      with {:ok, _} <- deleted do
        Journal.tombstone!(r.table, r.uid, r.stamp, "deleted at #{node.name}", origin: node)
        {:ok, nil}
      end
    end)
    |> case do
      {:ok, _} -> {"applied", nil}
      {:error, _changeset} -> {"refused", "still named on documents here, so it is kept"}
    end
  end

  # The same constraints the office's own deletes declare: a record that a
  # document names is kept.
  defp delete_changeset(%Customer{} = customer) do
    customer
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.no_assoc_constraint(:invoices)
    |> Ecto.Changeset.foreign_key_constraint(:id, name: :receipts_customer_id_fkey)
  end

  defp delete_changeset(%Item{} = item) do
    item
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.foreign_key_constraint(:id, name: :invoice_lines_item_id_fkey)
    |> Ecto.Changeset.foreign_key_constraint(:id, name: :credit_note_lines_item_id_fkey)
  end

  # Only the fields the desk sent are changed, so a desk never blanks what it
  # does not hold (a customer's address, an item's HSN code).
  defp desk_attrs("customers", p) do
    %{}
    |> take(p, "name", "name", &text/1)
    |> take(p, "mobile", "mobile", &text/1)
    |> take(p, "gstin", "gstin", &text/1)
    |> take(p, "place_of_supply", "place_of_supply", &States.from_desk/1)
    |> take(p, "credit_limit", "credit_limit", &decimal(&1, 2))
  end

  defp desk_attrs("items", p) do
    %{}
    |> take(p, "item_code", "item_code", &text/1)
    |> take(p, "description", "description", &text/1)
    |> take(p, "rate", "rate", &decimal(&1, 2))
    |> take(p, "tax_rate", "tax_rate", &decimal(&1, 2))
    |> take(p, "uom", "uom", &text/1)
    |> take(p, "barcode", "barcode", &text/1)
  end

  defp take(attrs, payload, from, to, convert) do
    if Map.has_key?(payload, from), do: Map.put(attrs, to, convert.(payload[from])), else: attrs
  end

  ## Ledger documents: staged, then stored whole

  defp stage_document(r) do
    held? = Repo.exists?(from x in Map.fetch!(@documents, r.table), where: x.uid == ^r.uid)

    cond do
      r.op == "delete" ->
        {"refused",
         "a ledger record cannot be deleted by sync — issue a credit note or an adjustment instead"}

      held? ->
        {"duplicate", nil}

      true ->
        {"pending", "waiting for the rest of the document"}
    end
  end

  @doc """
  Stores every document of this desk whose rows have all arrived. Called after
  each batch; safe to call at any time.
  """
  def materialise(%Node{} = node) do
    pending =
      Repo.all(
        from i in InboxRow,
          where: i.node_id == ^node.id and i.status == "pending",
          order_by: i.queue_id
      )

    # An update queued before the first sync supersedes the insert: the
    # latest row for each desk row is the one that counts.
    latest =
      pending
      |> Enum.group_by(&{&1.table_name, &1.row_id})
      |> Map.new(fn {key, rows} -> {key, List.last(rows)} end)

    for {{"invoices", _}, header} <- latest do
      materialise_document(node, :invoice, header, latest, pending)
    end

    for {{"credit_notes", _}, header} <- latest do
      materialise_document(node, :credit_note, header, latest, pending)
    end

    :ok
  end

  @shapes %{
    invoice: %{
      lines: "invoice_lines",
      parent_key: "invoice",
      schema: Invoice,
      line_schema: InvoiceLine
    },
    credit_note: %{
      lines: "credit_note_lines",
      parent_key: "credit_note",
      schema: CreditNote,
      line_schema: CreditNoteLine
    }
  }

  defp materialise_document(node, kind, header, latest, pending) do
    shape = Map.fetch!(@shapes, kind)

    lines =
      for {{table, _}, line} <- latest,
          table == shape.lines,
          names_parent?(line.payload, shape.parent_key, header),
          do: line

    rows = [header | lines]
    keys = MapSet.new(rows, &{&1.table_name, &1.row_id})
    all_rows = Enum.filter(pending, &MapSet.member?(keys, {&1.table_name, &1.row_id}))

    cond do
      Repo.exists?(from x in shape.schema, where: x.uid == ^header.uid) ->
        mark(all_rows, "duplicate", nil)

      not complete?(kind, header, lines) ->
        :waiting

      true ->
        case build(node, kind, header, lines) do
          {:wait, why} -> mark([header], "pending", why)
          {:ok, attrs} -> store(node, kind, shape, header, lines, attrs, all_rows)
        end
    end
  end

  defp names_parent?(payload, key, header) do
    case Ecto.UUID.cast(parent_uid(payload, key)) do
      {:ok, uid} -> uid == header.uid
      :error -> int(payload[key <> "_id"]) == header.row_id
    end
  end

  # The desk writes the header and its lines in one transaction but queues them
  # as separate rows. The header's taxable value is the sum of its lines', so
  # the document is whole once they add up (to the paisa per line, for
  # rounding).
  defp complete?(_kind, _header, []), do: false

  defp complete?(kind, header, lines) do
    subtotal = decimal(header.payload["subtotal"], 2) || Decimal.new(0)

    sum =
      lines
      |> Enum.map(&(line_taxable(kind, &1.payload) || Decimal.new(0)))
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

    tolerance = Decimal.mult(Decimal.new("0.01"), length(lines))
    Decimal.compare(Decimal.abs(Decimal.sub(sum, subtotal)), tolerance) != :gt
  end

  defp line_taxable(:invoice, p),
    do: decimal(p["taxable_value"], 2) || decimal(p["line_total"], 2)

  defp line_taxable(:credit_note, p), do: decimal(p["line_total"], 2)

  defp build(node, kind, header, lines) do
    with {:ok, parent} <- resolve_parent(node, kind, header.payload),
         {:ok, line_attrs} <- build_lines(node, kind, lines) do
      {:ok, header_attrs(node, kind, header, parent) |> Map.put("lines", line_attrs)}
    end
  end

  defp resolve_parent(node, :invoice, p),
    do: resolve(node, p, "customer", "customers", Customer)

  defp resolve_parent(node, :credit_note, p) do
    case resolve(node, p, "original_invoice", "invoices", Invoice) do
      {:ok, nil} -> {:wait, "its original invoice is not named"}
      other -> other
    end
  end

  defp build_lines(node, kind, lines) do
    Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, acc} ->
      case resolve(node, line.payload, "item", "items", Item) do
        {:ok, nil} -> {:halt, {:wait, "line #{line.row_id} names no item"}}
        {:ok, item_id} -> {:cont, {:ok, [line_attrs(node, kind, line, item_id) | acc]}}
        {:wait, why} -> {:halt, {:wait, why}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      wait -> wait
    end
  end

  # A parent is named by its uid when the desk sends one, otherwise by the
  # desk's own row id, looked up among the rows this desk has pushed. Never by
  # one of this server's ids.
  defp resolve(node, payload, key, table, schema) do
    uid_value = parent_uid(payload, key)
    local_id = int(payload[key <> "_id"])

    uid =
      case Ecto.UUID.cast(uid_value) do
        {:ok, uid} -> uid
        :error -> local_id && uid_for(node, table, local_id)
      end

    record = uid && Repo.one(from x in schema, where: x.uid == ^uid, select: x.id)

    # A customer the owner merged away is reached through its alias.
    record =
      case {record, schema, uid} do
        {nil, Customer, uid} when is_binary(uid) ->
          case Sales.customer_for_uid(uid) do
            %Customer{id: id} -> id
            nil -> nil
          end

        _ ->
          record
      end

    cond do
      record -> {:ok, record}
      is_nil(uid_value) and is_nil(local_id) -> {:ok, nil}
      true -> {:wait, "its #{String.replace(key, "_", " ")} has not reached this server yet"}
    end
  end

  # The desktop writes each foreign key's uid beside it, named after the column:
  # `customer_id` travels with `customer_id_uid`. `customer_uid` is read too.
  defp parent_uid(payload, key) do
    Enum.find_value([key <> "_id_uid", key <> "_uid"], fn name ->
      case payload[name] do
        value when is_binary(value) and value != "" -> value
        _ -> nil
      end
    end)
  end

  defp uid_for(node, table, row_id) do
    Repo.one(
      from i in InboxRow,
        where: i.node_id == ^node.id and i.table_name == ^table and i.row_id == ^row_id,
        order_by: [desc: i.queue_id],
        limit: 1,
        select: i.uid
    )
  end

  defp header_attrs(node, :invoice, header, customer_id) do
    p = header.payload
    amounts = amounts(p)

    Map.merge(amounts, %{
      "invoice_no" => text(p["invoice_no"]),
      "date" => date(p["date"]),
      "customer_id" => customer_id,
      "payment_type" => payment_type(p["payment_type"]),
      "round_off" => round_off(amounts),
      "created_by" => created_by(p),
      "store_node_id" => node.name,
      "node_id" => node.id,
      "client_id" => Integer.to_string(header.row_id)
    })
  end

  defp header_attrs(node, :credit_note, header, invoice_id) do
    p = header.payload

    Map.merge(amounts(p), %{
      "credit_note_no" => text(p["credit_note_no"]),
      "date" => date(p["date"]),
      "reason" => text(p["reason"]),
      "original_invoice_id" => invoice_id,
      "created_by" => created_by(p),
      "store_node_id" => node.name,
      "node_id" => node.id,
      "client_id" => Integer.to_string(header.row_id)
    })
  end

  defp amounts(p) do
    Map.new(~w(subtotal cgst sgst igst grand_total), &{&1, decimal(p[&1], 2) || Decimal.new(0)})
  end

  # What rounding to the rupee moved the total by. Derived from the desk's own
  # figures for display; none of them is changed.
  defp round_off(a) do
    diff =
      ~w(subtotal cgst sgst igst)
      |> Enum.reduce(a["grand_total"], &Decimal.sub(&2, a[&1]))

    if Decimal.compare(Decimal.abs(diff), 1) == :gt, do: Decimal.new("0.00"), else: diff
  end

  defp line_attrs(node, :invoice, line, item_id) do
    p = line.payload
    gross = decimal(p["line_total"], 2) || Decimal.new(0)
    taxable = line_taxable(:invoice, p) || gross

    %{
      "item_id" => item_id,
      "qty" => decimal(p["qty"], 3),
      "rate" => decimal(p["rate"], 2),
      "tax_rate" => decimal(p["tax_rate"], 2),
      "discount" => discount_percent(gross, taxable),
      "line_total" => taxable,
      "client_id" => Integer.to_string(line.row_id),
      "node_id" => node.id
    }
  end

  defp line_attrs(node, :credit_note, line, item_id) do
    p = line.payload

    %{
      "item_id" => item_id,
      "qty" => decimal(p["qty"], 3),
      "rate" => decimal(p["rate"], 2),
      "tax_rate" => decimal(p["tax_rate"], 2),
      "line_total" => decimal(p["line_total"], 2),
      "client_id" => Integer.to_string(line.row_id),
      "node_id" => node.id
    }
  end

  # The desk's line and invoice discounts, as the one percentage an office line
  # shows. Its taxable value is stored as sent; this is only the label.
  defp discount_percent(gross, taxable) do
    if Decimal.gt?(gross, 0) and Decimal.gt?(gross, taxable) do
      gross
      |> Decimal.sub(taxable)
      |> Decimal.mult(100)
      |> Decimal.div(gross)
      |> Decimal.round(2)
      |> Decimal.min(Decimal.new(100))
    else
      Decimal.new("0.00")
    end
  end

  defp store(node, kind, shape, header, lines, attrs, all_rows) do
    sync = [uid: header.uid, updated_at_ms: header.updated_at_ms, origin_node: node.name]

    Repo.transact(fn ->
      with {:ok, document} <- create(kind, attrs, sync) do
        # The lines were cast from attrs, which never carry identity; each
        # takes its uid and stamp from the row the desk sent for it.
        parent_field = if kind == :invoice, do: :invoice_id, else: :credit_note_id

        for line <- lines do
          from(l in shape.line_schema,
            where: field(l, ^parent_field) == ^document.id,
            where: l.client_id == ^Integer.to_string(line.row_id)
          )
          |> Repo.update_all(
            set: [uid: line.uid, updated_at_ms: line.updated_at_ms, origin_node: node.name]
          )
        end

        {:ok, document}
      end
    end)
    |> case do
      {:ok, _document} -> mark(all_rows, "applied", nil)
      {:error, changeset} -> mark(all_rows, "refused", errors_text(changeset))
    end
  end

  defp create(:invoice, attrs, sync), do: Sales.create_invoice(attrs, sync)
  defp create(:credit_note, attrs, sync), do: Sales.create_credit_note(attrs, sync)

  defp mark(rows, status, detail) do
    ids = Enum.map(rows, & &1.id)

    Repo.update_all(from(i in InboxRow, where: i.id in ^ids),
      set: [status: status, detail: truncate(detail), updated_at: DateTime.utc_now(:second)]
    )

    :ok
  end

  # Rows reported as pending may have been stored by materialise/1 since.
  defp refresh_pending(node, results) do
    ids = for %{status: "pending", id: id} <- results, do: id

    now =
      Repo.all(
        from i in InboxRow,
          where: i.node_id == ^node.id and i.queue_id in ^ids,
          select: {i.queue_id, {i.status, i.detail}}
      )
      |> Map.new()

    Enum.map(results, fn
      %{status: "pending", id: id} = result ->
        {status, detail} = Map.get(now, id, {"pending", result.detail})
        %{result | status: status, detail: detail}

      result ->
        result
    end)
  end

  ## Tables this server keeps as sent

  defp apply_raw(node, r) do
    existing = Repo.get_by(RawRow, table_name: r.table, uid: r.uid)

    local =
      if existing,
        do: {existing.updated_at_ms, existing.origin_node},
        else: Journal.local_stamp(r.table, r.uid)

    case Merge.decide(r.table, local, r.stamp, r.op) do
      :keep -> {"kept", "a newer version is held here"}
      :already_have -> {"duplicate", nil}
      {:refuse, why} -> {"refused", why}
      :accept -> store_raw(node, r, existing)
    end
  end

  defp store_raw(node, r, existing) do
    relay? = Merge.class_of(r.table) == :catalogue

    Repo.transact(fn ->
      cond do
        r.op == "delete" and Merge.class_of(r.table) == :ledger ->
          {:error, :ledger_delete}

        r.op == "delete" ->
          if existing, do: Repo.delete!(existing)
          Journal.tombstone!(r.table, r.uid, r.stamp, "deleted at #{node.name}", origin: node)
          {:ok, nil}

        true ->
          Journal.clear_tombstone!(r.table, r.uid)
          {ms, origin} = r.stamp

          Repo.insert!(
            %RawRow{
              table_name: r.table,
              uid: r.uid,
              node_id: (existing && existing.node_id) || node.id,
              updated_at_ms: ms,
              origin_node: origin,
              payload: r.payload
            },
            on_conflict: {:replace, [:updated_at_ms, :origin_node, :payload, :updated_at]},
            conflict_target: [:table_name, :uid]
          )

          if relay?, do: Journal.record!(r.table, r.uid, origin: node)
          {:ok, nil}
      end
    end)
    |> case do
      {:ok, _} ->
        {"applied", nil}

      {:error, :ledger_delete} ->
        {"refused",
         "a ledger record cannot be deleted by sync — issue a credit note or an adjustment instead"}
    end
  end

  ## Values

  defp int(value) when is_integer(value), do: value

  defp int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp int(_value), do: nil

  defp text(nil), do: nil

  defp text(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp text(value) when is_number(value), do: to_string(value)
  defp text(_value), do: nil

  defp decimal(value, places) when is_integer(value),
    do: Decimal.new(value) |> Decimal.round(places)

  defp decimal(value, places) when is_float(value),
    do: Decimal.from_float(value) |> Decimal.round(places)

  defp decimal(value, places) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {decimal, ""} -> Decimal.round(decimal, places)
      _ -> nil
    end
  end

  defp decimal(_value, _places), do: nil

  # The desk stores a date, sometimes with a time after it.
  defp date(value) when is_binary(value) do
    case Date.from_iso8601(String.slice(value, 0, 10)) do
      {:ok, date} -> date
      {:error, _} -> nil
    end
  end

  defp date(_value), do: nil

  @payment_types %{"cash" => "Cash", "upi" => "UPI", "card" => "Card", "credit" => "Credit"}

  defp payment_type(value) when is_binary(value) do
    key = value |> String.trim() |> String.downcase()
    Map.get(@payment_types, key, String.capitalize(key))
  end

  defp payment_type(_value), do: nil

  defp created_by(p) do
    case p["created_by_user_id"] do
      nil -> nil
      id -> "desk user #{id}"
    end
  end

  defp truncate(nil), do: nil
  defp truncate(text), do: String.slice(text, 0, 255)

  defp errors_text(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Regex.replace(~r/%{(\w+)}/, message, fn _whole, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> flatten_errors()
    |> Enum.join("; ")
  end

  defp errors_text(other), do: inspect(other)

  defp flatten_errors(errors, prefix \\ "") do
    Enum.flat_map(errors, fn
      {field, [first | _] = list} when is_map(first) ->
        list
        |> Enum.with_index(1)
        |> Enum.flat_map(fn {nested, i} -> flatten_errors(nested, "#{prefix}#{field} #{i} ") end)

      {field, messages} when is_list(messages) ->
        Enum.map(messages, &"#{prefix}#{field} #{&1}")

      {field, nested} when is_map(nested) ->
        flatten_errors(nested, "#{prefix}#{field} ")
    end)
  end
end
