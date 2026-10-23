defmodule RealinvoiceCloud.Exports.Registers do
  @moduledoc """
  The registers an accountant asks for, for any period, as plain tables
  (`%{columns: [{label, kind}], rows: [[value]]}`) — shown on screen and
  exported as CSV, singly or all together as a ZIP.

  | Register | Contents |
  |---|---|
  | `sales` | every invoice dated in the period, cancelled ones marked |
  | `purchases` | every purchase bill dated in the period |
  | `receipts` | money received |
  | `payments` | money paid to vendors |
  | `gst_summary` | approximate GST position by month |
  | `receivables` | what customers owe, as at the end of the period |
  | `payables` | what is owed to vendors, as at the end of the period |
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Exports.Csv
  alias RealinvoiceCloud.Gst.Gstr1
  alias RealinvoiceCloud.Gst.Position
  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.Payables
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Invoice
  alias RealinvoiceCloud.Sales.Receipts
  alias RealinvoiceCloud.Sales.Receivables

  @registers [
    {"sales", "Sales register"},
    {"purchases", "Purchase register"},
    {"receipts", "Receipt register"},
    {"payments", "Payment register"},
    {"gst_summary", "GST summary"},
    {"receivables", "Receivables"},
    {"payables", "Payables"}
  ]

  def registers, do: @registers
  def register?(key), do: key in Enum.map(@registers, &elem(&1, 0))
  def label(key), do: @registers |> List.keyfind(key, 0) |> elem(1)

  @doc "One register for `from`..`to`."
  def table("sales", from, to) do
    invoices =
      Invoice
      |> where([i], i.date >= ^from and i.date <= ^to)
      |> Sales.with_credit_totals()
      |> order_by([i], asc: i.date, asc: i.store_node_id, asc: i.invoice_no)
      |> preload(:customer)
      |> Repo.all()

    received = Receipts.received_by_invoice(Enum.map(invoices, & &1.id))

    %{
      columns: [
        {"Invoice no", :text},
        {"Date", :date},
        {"Desk", :text},
        {"Customer", :text},
        {"GSTIN", :text},
        {"Place of supply", :text},
        {"Payment", :text},
        {"Taxable value", :money},
        {"CGST", :money},
        {"SGST", :money},
        {"IGST", :money},
        {"Round off", :money},
        {"Invoice total", :money},
        {"Credited", :money},
        {"Net", :money},
        {"Outstanding", :money},
        {"Status", :text}
      ],
      rows:
        Enum.map(invoices, fn i ->
          [
            i.invoice_no,
            i.date,
            i.store_node_id,
            (i.customer && i.customer.name) || "Counter sale",
            i.customer && i.customer.gstin,
            i.customer && i.customer.place_of_supply,
            i.payment_type,
            i.subtotal,
            i.cgst,
            i.sgst,
            i.igst,
            i.round_off,
            i.grand_total,
            Sales.credited_total(i),
            if(i.status == "cancelled", do: Decimal.new(0), else: Sales.net_total(i)),
            Receipts.outstanding(i, Map.get(received, i.id, Decimal.new(0))),
            i.status
          ]
        end)
    }
  end

  def table("purchases", from, to) do
    bills =
      Purchases.list_bills(%{from: from, to: to})
      |> Enum.sort_by(&{Date.to_gregorian_days(&1.bill_date), &1.id})

    %{
      columns: [
        {"Reference", :text},
        {"Vendor bill no", :text},
        {"Bill date", :date},
        {"Vendor", :text},
        {"GSTIN", :text},
        {"State", :text},
        {"Taxable value", :money},
        {"CGST", :money},
        {"SGST", :money},
        {"IGST", :money},
        {"Total", :money},
        {"ITC eligible", :text},
        {"Reverse charge", :text},
        {"Paid", :money},
        {"Outstanding", :money},
        {"Status", :text}
      ],
      rows:
        Enum.map(bills, fn b ->
          [
            b.reference,
            b.bill_no,
            b.bill_date,
            b.vendor.name,
            b.vendor.gstin,
            b.vendor.state,
            b.subtotal,
            b.cgst,
            b.sgst,
            b.igst,
            b.grand_total,
            b.itc_eligible,
            b.reverse_charge,
            b.paid_total,
            Purchases.bill_outstanding(b),
            b.status
          ]
        end)
    }
  end

  def table("receipts", from, to) do
    receipts =
      Receipts.list_receipts()
      |> Enum.filter(&(Date.compare(&1.date, from) != :lt and Date.compare(&1.date, to) != :gt))
      |> Enum.reverse()

    %{
      columns: [
        {"Receipt no", :text},
        {"Date", :date},
        {"Customer", :text},
        {"Mode", :text},
        {"Reference", :text},
        {"Amount", :money},
        {"TDS", :money},
        {"Allocated", :money},
        {"On account", :money},
        {"Invoices", :text},
        {"Status", :text}
      ],
      rows:
        Enum.map(receipts, fn r ->
          allocated = Enum.reduce(r.allocations, Decimal.new("0.00"), &Decimal.add(&2, &1.amount))

          [
            r.number,
            r.date,
            r.customer.name,
            r.mode,
            r.reference,
            r.amount,
            r.tds_amount,
            allocated,
            r.amount |> Decimal.add(r.tds_amount) |> Decimal.sub(allocated),
            Enum.map_join(r.allocations, " ", & &1.invoice.invoice_no),
            r.status
          ]
        end)
    }
  end

  def table("payments", from, to) do
    payments =
      Purchases.list_payments()
      |> Enum.filter(&(Date.compare(&1.date, from) != :lt and Date.compare(&1.date, to) != :gt))
      |> Enum.reverse()

    %{
      columns: [
        {"Payment no", :text},
        {"Date", :date},
        {"Vendor", :text},
        {"Mode", :text},
        {"Reference", :text},
        {"Amount", :money},
        {"TDS", :money},
        {"Bills", :text},
        {"Status", :text}
      ],
      rows:
        Enum.map(payments, fn p ->
          [
            p.number,
            p.date,
            p.vendor.name,
            p.mode,
            p.reference,
            p.amount,
            p.tds_amount,
            Enum.map_join(p.allocations, " ", & &1.purchase_bill.bill_no),
            p.status
          ]
        end)
    }
  end

  def table("gst_summary", from, to) do
    %{rows: rows, total: total} = Position.monthly(from, to)

    %{
      columns: [
        {"Month", :text},
        {"GST on sales", :money},
        {"Reverse charge payable", :money},
        {"GST on purchases (ITC)", :money},
        {"Approx GST payable", :money},
        {"Sales CGST", :money},
        {"Sales SGST", :money},
        {"Sales IGST", :money},
        {"ITC CGST", :money},
        {"ITC SGST", :money},
        {"ITC IGST", :money}
      ],
      rows:
        Enum.map(rows ++ [total], fn r ->
          [
            r.month,
            r.output.total,
            r.rcm.total,
            r.input.total,
            r.payable,
            r.output.cgst,
            r.output.sgst,
            r.output.igst,
            r.input.cgst,
            r.input.sgst,
            r.input.igst
          ]
        end)
    }
  end

  def table("receivables", _from, to) do
    %{
      columns: [
        {"Customer", :text},
        {"Invoice no", :text},
        {"Invoice date", :date},
        {"Due", :date},
        {"Days overdue", :number},
        {"Outstanding", :money}
      ],
      rows:
        Enum.map(Receivables.open_items(to), fn r ->
          [
            r.customer.name,
            r.invoice.invoice_no,
            r.invoice.date,
            r.due,
            r.days_overdue,
            r.outstanding
          ]
        end)
    }
  end

  def table("payables", _from, to) do
    %{
      columns: [
        {"Vendor", :text},
        {"Reference", :text},
        {"Vendor bill no", :text},
        {"Bill date", :date},
        {"Due", :date},
        {"Days overdue", :number},
        {"Outstanding", :money}
      ],
      rows:
        Enum.map(Payables.open_items(to), fn r ->
          [
            r.vendor.name,
            r.bill.reference,
            r.bill.bill_no,
            r.bill.bill_date,
            r.due,
            r.days_overdue,
            r.outstanding
          ]
        end)
    }
  end

  @doc "One register as CSV."
  def csv(key, from, to), do: key |> table(from, to) |> Csv.encode()

  @doc """
  Every register plus the GSTR-1 sections for the period, as one ZIP binary.
  """
  def zip(from, to) do
    period = "#{Date.to_iso8601(from)}_to_#{Date.to_iso8601(to)}"
    gstr1 = Gstr1.gstr1(from, to)

    files =
      Enum.map(@registers, fn {key, _} -> {~c"#{key}_#{period}.csv", csv(key, from, to)} end) ++
        Enum.map(Gstr1.sections(), fn {key, _} ->
          {~c"gstr1/#{key}_#{period}.csv", Gstr1.csv(gstr1, key)}
        end)

    {:ok, {_name, binary}} = :zip.create(~c"realinvoice_#{period}.zip", files, [:memory])
    binary
  end
end
