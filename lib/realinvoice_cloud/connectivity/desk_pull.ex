defmodule RealinvoiceCloud.Connectivity.DeskPull do
  @moduledoc """
  What a desk learns from this server (`POST /api/sync/v2/pull`), in the
  desktop app's own `PullResponse` shape:

      %{
        rows: [%{server_seq, table_name, uid, op, updated_at_ms, origin_node, payload}],
        cursor: 1234,   # the highest server_seq in this page
        more: false
      }

  The desk sends back the cursor it last applied and receives what was
  journaled after it (`RealinvoiceCloud.Connectivity.Journal`):

    * the shared catalogue — customers, items, and the catalogue-class tables
      kept as sent (price lists, quotations) — written by the office or by any
      other desk;
    * the office's cancellation of one of **this desk's** invoices
      (`invoice_cancellations`), and nothing about any other desk's documents;
    * the business profile (`company_profile`) every desk prints as the
      supplier on its invoices, whenever the owner saves it.

  A desk is never sent a change it wrote itself. Each row is the record as it
  stands now, with its current stamp, so a page re-pulled after a retry merges
  to nothing on the desk. A customer with no mobile number is not sent: the
  desktop cannot hold one.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Company.Profile
  alias RealinvoiceCloud.Connectivity.{Change, Journal, Node, RawRow, Tombstone}
  alias RealinvoiceCloud.Gst.States
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.{Customer, Invoice}

  @default_limit 200
  @max_limit 500

  @doc "Parses a requested page size."
  def limit(value) when is_integer(value) and value > 0, do: min(value, @max_limit)
  def limit(_value), do: @default_limit

  @doc """
  One page of changes after `cursor` for `node`.
  """
  def changes(%Node{} = node, cursor, limit \\ @default_limit) do
    cursor = if is_integer(cursor) and cursor > 0, do: cursor, else: 0
    limit = limit(limit)

    page =
      Repo.all(
        from c in Change,
          where: c.server_seq > ^cursor,
          where: is_nil(c.audience_node_id) or c.audience_node_id == ^node.id,
          where: is_nil(c.origin_node_id) or c.origin_node_id != ^node.id,
          order_by: c.server_seq,
          limit: ^(limit + 1)
      )

    more = length(page) > limit
    page = Enum.take(page, limit)
    next_cursor = if page == [], do: cursor, else: List.last(page).server_seq

    rows =
      page
      |> latest_per_record()
      |> Enum.flat_map(&render/1)

    %{rows: rows, cursor: next_cursor, more: more}
  end

  # A record changed three times in one page is sent once, in the place of its
  # last change, so parents still come before the children that follow them.
  defp latest_per_record(changes) do
    last = Map.new(changes, &{{&1.table_name, &1.uid}, &1.server_seq})
    Enum.filter(changes, &(last[{&1.table_name, &1.uid}] == &1.server_seq))
  end

  defp render(%Change{op: "delete"} = change) do
    case Repo.get_by(Tombstone, table_name: change.table_name, uid: change.uid) do
      nil ->
        []

      tombstone ->
        payload = merged_into(%{"uid" => change.uid}, change)
        [row(change, "delete", {tombstone.deleted_at_ms, tombstone.origin_node}, payload)]
    end
  end

  defp render(%Change{table_name: "customers"} = change) do
    case Repo.get_by(Customer, uid: change.uid) do
      %Customer{mobile: mobile} = c when is_binary(mobile) and mobile != "" ->
        [row(change, "update", stamp(c), customer_payload(c))]

      _gone_or_no_mobile ->
        []
    end
  end

  defp render(%Change{table_name: "items"} = change) do
    case Repo.get_by(Item, uid: change.uid) do
      nil -> []
      item -> [row(change, "update", stamp(item), item_payload(item))]
    end
  end

  # The business profile a desk prints as the supplier on its own invoices. One
  # record; the stamp is the journal entry's own time, which is unique per save
  # (the profile's updated_at is whole seconds) and the same on every re-pull.
  defp render(%Change{table_name: "company_profile"} = change) do
    profile = Company.profile()
    ms = DateTime.to_unix(change.inserted_at, :millisecond)
    [row(change, "update", {ms, Journal.office()}, company_payload(profile))]
  end

  defp render(%Change{table_name: "invoice_cancellations"} = change) do
    case Repo.get_by(Invoice, uid: change.uid, status: "cancelled") do
      nil ->
        []

      invoice ->
        cancelled_ms = DateTime.to_unix(invoice.cancelled_at, :millisecond)

        [
          row(change, "insert", {cancelled_ms, "CLOUD"}, %{
            "uid" => invoice.uid,
            "invoice_uid" => invoice.uid,
            "invoice_no" => invoice.invoice_no,
            "cancelled_at" => DateTime.to_iso8601(invoice.cancelled_at),
            "reason" => invoice.cancel_reason
          })
        ]
    end
  end

  defp render(%Change{} = change) do
    case Repo.get_by(RawRow, table_name: change.table_name, uid: change.uid) do
      nil -> []
      raw -> [row(change, "update", {raw.updated_at_ms, raw.origin_node}, raw.payload)]
    end
  end

  # A customer deleted by a merge names the record it was merged into. A desk that
  # holds the two as one record (it saw them under one mobile) then retires the
  # merged-away uid and keeps the customer, where an ordinary deletion removes it.
  defp merged_into(payload, %Change{table_name: "customers", uid: uid}) do
    case Sales.customer_for_uid(uid) do
      %Customer{uid: kept} -> Map.put(payload, "merged_into", kept)
      nil -> payload
    end
  end

  defp merged_into(payload, _change), do: payload

  defp row(change, op, {ms, origin}, payload) do
    %{
      server_seq: change.server_seq,
      table_name: change.table_name,
      uid: change.uid,
      op: op,
      updated_at_ms: ms,
      origin_node: origin,
      payload: payload
    }
  end

  defp stamp(record), do: {record.updated_at_ms, record.origin_node}

  # The desktop's own field names. place_of_supply is its two-letter code.
  defp customer_payload(%Customer{} = c) do
    %{
      "uid" => c.uid,
      "name" => c.name,
      "mobile" => c.mobile,
      "gstin" => c.gstin,
      "place_of_supply" => States.abbreviation(c.place_of_supply),
      "credit_limit" => number(c.credit_limit),
      "address" => c.address,
      "email" => c.email
    }
  end

  defp item_payload(%Item{} = item) do
    %{
      "uid" => item.uid,
      "item_code" => item.item_code,
      "description" => item.description,
      "rate" => number(item.rate),
      "tax_rate" => number(item.tax_rate),
      "uom" => item.uom || "NOS",
      "barcode" => item.barcode,
      "hsn_sac" => item.hsn_sac
    }
  end

  # The desktop's names. Its state is the two-letter code its GST split compares
  # against a customer's place of supply.
  defp company_payload(%Profile{} = p) do
    %{
      "uid" => Journal.company_uid(),
      "legal_name" => p.legal_name,
      "trade_name" => p.trade_name,
      "address" => p.address,
      "state" => States.abbreviation(p.state),
      "gstin" => p.gstin,
      "pan" => p.pan,
      "phone" => p.phone,
      "email" => p.email,
      "bank_name" => p.bank_name,
      "bank_account" => p.bank_account,
      "ifsc" => p.ifsc,
      "upi_id" => p.upi_id,
      "invoice_terms" => p.invoice_terms
    }
  end

  # The desktop reads amounts as JSON numbers.
  defp number(nil), do: nil
  defp number(%Decimal{} = d), do: Decimal.to_float(d)
end
