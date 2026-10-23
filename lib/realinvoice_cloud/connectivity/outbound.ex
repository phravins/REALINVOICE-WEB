defmodule RealinvoiceCloud.Connectivity.Outbound do
  @moduledoc """
  Web → desk sync: what a billing desk should learn from the back office.

  A desk pulls with a cursor and receives, oldest change first:

    * `company` — the business profile (name, GSTIN, state, bank details) it
      prints on its own invoices
    * `customer` / `item` — records the office created (desk id `CLOUD`), so
      every till bills the same customers and catalogue
    * `payment_status` — for **this desk's own** invoices, what customer
      receipts have settled and what is still owed
    * `invoice_status` — for **this desk's own** invoices, a cancellation the
      owner made in the back office, so the desk can mark its copy cancelled

  A desk never receives another desk's records. The cursor is opaque to the
  desk (a base64 of the last change's timestamp, kind and id), so the order is
  total and no change is skipped or repeated between pages.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Company.Profile
  alias RealinvoiceCloud.Connectivity.Node
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Customer
  alias RealinvoiceCloud.Sales.Invoice
  alias RealinvoiceCloud.Sales.ReceiptAllocation
  alias RealinvoiceCloud.Sales.Receipts

  @max_limit 500
  @ranks %{
    "company" => 1,
    "customer" => 2,
    "item" => 3,
    "payment_status" => 4,
    "invoice_status" => 5
  }
  @epoch ~U[1970-01-01 00:00:00Z]

  @doc """
  Changes after `cursor` (nil for everything), at most `limit`. Returns
  `{:ok, %{changes: [...], next_cursor: binary, has_more: boolean}}` or
  `{:error, :bad_cursor}`.
  """
  def changes(%Node{} = node, cursor, limit \\ @max_limit) do
    limit = limit |> max(1) |> min(@max_limit)

    with {:ok, position} <- decode_cursor(cursor) do
      rows =
        [
          company(position, limit),
          customers(position, limit),
          items(position, limit),
          payment_status(node, position, limit),
          invoice_status(node, position, limit)
        ]
        |> Enum.concat()
        |> Enum.sort_by(&{DateTime.to_unix(&1.updated_at), @ranks[&1.type], &1.cloud_id})

      page = Enum.take(rows, limit)
      last = List.last(page)

      {:ok,
       %{
         changes: page,
         next_cursor: if(last, do: encode_cursor(last), else: cursor || encode_cursor(nil)),
         has_more: length(rows) > limit
       }}
    end
  end

  ## Sources

  defp company(position, limit) do
    Profile
    |> after_position(position, "company")
    |> order_by([p], asc: p.updated_at, asc: p.id)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.map(fn p ->
      change("company", p.id, p.updated_at, %{
        legal_name: p.legal_name,
        trade_name: p.trade_name,
        address: p.address,
        state: p.state,
        gstin: p.gstin,
        pan: p.pan,
        phone: p.phone,
        email: p.email,
        bank_name: p.bank_name,
        bank_account: p.bank_account,
        ifsc: p.ifsc,
        upi_id: p.upi_id,
        invoice_terms: p.invoice_terms,
        books_locked_until: p.books_locked_until
      })
    end)
  end

  defp customers(position, limit) do
    Customer
    |> where([c], c.store_node_id == ^Sales.cloud_desk())
    |> after_position(position, "customer")
    |> order_by([c], asc: c.updated_at, asc: c.id)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.map(fn c ->
      change("customer", c.id, c.updated_at, %{
        name: c.name,
        gstin: c.gstin,
        pan: c.pan,
        place_of_supply: c.place_of_supply,
        address: c.address,
        mobile: c.mobile,
        email: c.email,
        credit_days: c.credit_days
      })
    end)
  end

  defp items(position, limit) do
    Item
    |> where([i], i.store_node_id == ^Sales.cloud_desk())
    |> after_position(position, "item")
    |> order_by([i], asc: i.updated_at, asc: i.id)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.map(fn i ->
      change("item", i.id, i.updated_at, %{
        item_code: i.item_code,
        description: i.description,
        hsn_sac: i.hsn_sac,
        kind: i.kind,
        uom: i.uom,
        rate: i.rate,
        tax_rate: i.tax_rate
      })
    end)
  end

  # One row per invoice of this desk whose receipts changed, stamped with the
  # latest change to any receipt or allocation against it.
  defp payment_status(%Node{id: node_id}, position, limit) do
    changed =
      from a in ReceiptAllocation,
        join: r in assoc(a, :receipt),
        join: i in assoc(a, :invoice),
        where: i.node_id == ^node_id,
        group_by: i.id,
        select: %{
          id: i.id,
          updated_at: max(fragment("GREATEST(?, ?)", a.updated_at, r.updated_at))
        }

    ids_with_time =
      from(s in subquery(changed))
      |> after_position(position, "payment_status")
      |> order_by([s], asc: s.updated_at, asc: s.id)
      |> limit(^limit)
      |> Repo.all()

    invoices =
      Invoice
      |> where([i], i.id in ^Enum.map(ids_with_time, & &1.id))
      |> Sales.with_credit_totals()
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    received = Receipts.received_by_invoice(Map.keys(invoices))

    Enum.map(ids_with_time, fn %{id: id, updated_at: at} ->
      invoice = Map.fetch!(invoices, id)
      got = Map.get(received, id, Decimal.new("0.00"))

      change("payment_status", id, at, %{
        invoice_client_id: invoice.client_id,
        invoice_no: invoice.invoice_no,
        net_total: Sales.net_total(invoice),
        received: got,
        outstanding: Receipts.outstanding(invoice, got)
      })
    end)
  end

  # One row per invoice of this desk that the owner cancelled in the office,
  # stamped with the invoice's updated_at (set by Sales.cancel_invoice/3; ingest
  # never rewrites a desk invoice, so nothing else moves it).
  defp invoice_status(%Node{id: node_id}, position, limit) do
    Invoice
    |> where([i], i.node_id == ^node_id and i.status == "cancelled")
    |> after_position(position, "invoice_status")
    |> order_by([i], asc: i.updated_at, asc: i.id)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.map(fn i ->
      change("invoice_status", i.id, i.updated_at, %{
        invoice_client_id: i.client_id,
        invoice_no: i.invoice_no,
        status: i.status,
        cancelled_at: i.cancelled_at,
        cancel_reason: i.cancel_reason
      })
    end)
  end

  # Strictly after the cursor in (updated_at, kind, id) order.
  defp after_position(query, {at, rank, id}, type) do
    own = @ranks[type]

    cond do
      own > rank -> where(query, [r], r.updated_at >= ^at)
      own < rank -> where(query, [r], r.updated_at > ^at)
      true -> where(query, [r], r.updated_at > ^at or (r.updated_at == ^at and r.id > ^id))
    end
  end

  defp change(type, id, updated_at, data) do
    %{type: type, cloud_id: id, updated_at: to_utc(updated_at), data: data}
  end

  defp to_utc(%DateTime{} = at), do: DateTime.truncate(at, :second)

  defp to_utc(%NaiveDateTime{} = at),
    do: at |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second)

  ## Cursor

  defp encode_cursor(nil), do: encode_cursor(%{updated_at: @epoch, type: "company", cloud_id: 0})

  defp encode_cursor(%{updated_at: at, type: type, cloud_id: id}) do
    %{"t" => DateTime.to_unix(at), "r" => @ranks[type], "i" => id}
    |> Jason.encode!()
    |> Base.url_encode64(padding: false)
  end

  defp decode_cursor(nil), do: {:ok, {@epoch, 0, 0}}
  defp decode_cursor(""), do: {:ok, {@epoch, 0, 0}}

  defp decode_cursor(cursor) when is_binary(cursor) do
    with {:ok, json} <- Base.url_decode64(cursor, padding: false),
         {:ok, %{"t" => t, "r" => r, "i" => i}}
         when is_integer(t) and is_integer(r) and is_integer(i) <-
           Jason.decode(json),
         {:ok, at} <- DateTime.from_unix(t) do
      {:ok, {at, r, i}}
    else
      _ -> {:error, :bad_cursor}
    end
  end

  defp decode_cursor(_), do: {:error, :bad_cursor}
end
