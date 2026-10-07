defmodule RealinvoiceCloud.Reports do
  @moduledoc """
  GST return working papers, laid out the way GSTR-1 asks for them.

  This is what a business hands its CA at the end of a month: every outward
  supply in the period, sorted into the tables of the return.

    * **B2B** (table 4A) — invoices to registered buyers, rate-wise
    * **B2CL** (table 5) — inter-state invoices to unregistered buyers above
      `b2cl_threshold/0`
    * **B2CS** (table 7) — every other unregistered sale, by place of supply and rate
    * **CDNR / CDNUR** (table 9B) — credit notes, registered and unregistered
    * **HSN** (table 12) — by HSN/SAC, unit and rate, split B2B and B2C
    * **Documents issued** (table 13) — each series' first and last number

  ## What is stored and what is derived

  Header figures (taxable value, CGST, SGST, IGST, totals) are the documents'
  own, as stored — the summary and the credit-note tables use nothing else.

  The rate-wise and HSN-wise tables need tax *per line*, which no document
  stores. Those are derived from each line's stored taxable value and rate,
  rounded per line the same way `RealinvoiceCloud.Billing.Gst` does. A desk is
  free to round differently, so the derived total is reconciled against the
  headers and the difference is reported rather than hidden — the CA sees it,
  and no desk figure is ever rewritten.

  Uploading to the GST portal (JSON for the offline tool) is out of scope; the
  CSV export is a working paper, not a return.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Billing.CreditNote
  alias RealinvoiceCloud.Billing.Gst
  alias RealinvoiceCloud.Billing.IndianStates
  alias RealinvoiceCloud.Billing.Invoice
  alias RealinvoiceCloud.Repo

  # Since 1 August 2024 (Notification 12/2024-CT) an inter-state invoice to an
  # unregistered buyer is reported invoice-wise in B2CL once it exceeds ₹1 lakh
  # (it was ₹2.5 lakh before).
  @b2cl_threshold Decimal.new("100000")

  @sections [
    {"summary", "Summary"},
    {"b2b", "B2B"},
    {"b2cl", "B2CL"},
    {"b2cs", "B2CS"},
    {"cdnr", "Credit notes · registered"},
    {"cdnur", "Credit notes · unregistered"},
    {"hsn", "HSN summary"},
    {"docs", "Documents issued"}
  ]

  @doc "The invoice value above which an inter-state B2C sale is reported in B2CL."
  def b2cl_threshold, do: @b2cl_threshold

  @doc "The report's sections as `{key, label}`, in return order."
  def sections, do: @sections

  @doc "Whether a section key exists."
  def section?(key), do: key in Enum.map(@sections, &elem(&1, 0))

  @doc """
  Builds every section for invoices and credit notes dated `from`..`to`.

  Options: `:node` — restrict to one desk's documents.
  """
  def gstr1(%Date{} = from, %Date{} = to, opts \\ []) do
    node = blank_to_nil(opts[:node])
    invoices = load_invoices(from, to, node)
    credit_notes = load_credit_notes(from, to, node)

    {b2b, b2c} = Enum.split_with(invoices, &registered?/1)
    {b2cl, b2cs} = Enum.split_with(b2c, &b2cl?/1)
    {cdnr, cdnur} = Enum.split_with(credit_notes, &registered?(&1.original_invoice))

    derived_tax = invoices |> Enum.flat_map(&line_rows/1) |> sum(& &1.tax)
    header_tax = sum(invoices, &invoice_tax/1)

    %{
      from: from,
      to: to,
      node: node,
      invoice_count: length(invoices),
      credit_note_count: length(credit_notes),
      summary: summary(invoices, credit_notes),
      b2b: Enum.flat_map(b2b, &rate_rows/1),
      b2cl: Enum.flat_map(b2cl, &rate_rows/1),
      b2cs: b2cs_rows(b2cs),
      cdnr: Enum.map(cdnr, &credit_row/1),
      cdnur: Enum.map(cdnur, &credit_row/1),
      hsn: hsn_rows(b2b, "B2B") ++ hsn_rows(b2c, "B2C"),
      missing_hsn: missing_hsn(invoices),
      docs: documents_issued(invoices, credit_notes),
      reconciliation: %{
        header_tax: header_tax,
        derived_tax: derived_tax,
        difference: Decimal.sub(header_tax, derived_tax)
      }
    }
  end

  ## Loading

  defp load_invoices(from, to, node) do
    Invoice
    |> where([i], i.date >= ^from and i.date <= ^to)
    |> by_node(node)
    |> order_by([i], asc: i.date, asc: i.store_node_id, asc: i.invoice_no)
    |> preload([:customer, lines: :item])
    |> Repo.all()
  end

  defp load_credit_notes(from, to, node) do
    CreditNote
    |> where([c], c.date >= ^from and c.date <= ^to)
    |> by_node(node)
    |> order_by([c], asc: c.date, asc: c.credit_note_no)
    |> preload(original_invoice: :customer)
    |> Repo.all()
  end

  defp by_node(query, nil), do: query
  defp by_node(query, node), do: where(query, [d], d.store_node_id == ^node)

  ## Classification

  defp registered?(%Invoice{customer: %{gstin: gstin}}) when is_binary(gstin) and gstin != "",
    do: true

  defp registered?(_invoice), do: false

  # The stored tax says which regime the desk applied; only a nil-rated invoice
  # (no tax at all) falls back to comparing the place of supply.
  defp inter_state?(%Invoice{} = invoice) do
    cond do
      positive?(invoice.igst) -> true
      positive?(invoice.cgst) or positive?(invoice.sgst) -> false
      true -> not Gst.intra_state?(place_of_supply(invoice))
    end
  end

  defp b2cl?(invoice),
    do: inter_state?(invoice) and Decimal.gt?(invoice.grand_total, @b2cl_threshold)

  # Where the supply is taxed: the recorded place of supply, else the state in
  # the buyer's GSTIN, else (a counter sale) the home state.
  defp place_of_supply(%Invoice{customer: %{place_of_supply: pos}})
       when is_binary(pos) and pos != "",
       do: pos

  defp place_of_supply(%Invoice{customer: %{gstin: gstin}}) when is_binary(gstin) do
    IndianStates.from_gstin(gstin) || Gst.home_state()
  end

  defp place_of_supply(_invoice), do: Gst.home_state()

  @doc """
  A place of supply as the return writes it: `"29-Karnataka"`.
  """
  def pos_label(name) when is_binary(name) do
    case Enum.find(IndianStates.options(), fn {state, _code} -> state == name end) do
      {state, code} -> "#{code}-#{state}"
      nil -> name
    end
  end

  def pos_label(_name), do: "—"

  ## Lines and rates

  # Every line with its derived tax and the regime of its invoice.
  defp line_rows(%Invoice{} = invoice) do
    inter? = inter_state?(invoice)

    Enum.map(invoice.lines, fn line ->
      taxable = to_decimal(line.line_total)
      rate = to_decimal(line.tax_rate)
      tax = taxable |> Decimal.mult(rate) |> Decimal.div(100) |> Decimal.round(2)
      {cgst, sgst, igst} = split(tax, inter?)

      %{
        invoice: invoice,
        hsn: Gst.line_hsn(line),
        uom: uqc(line.item && line.item.uom),
        description: line.item && (line.item.description || line.item.item_code),
        qty: to_decimal(line.qty),
        rate: rate,
        taxable: taxable,
        tax: tax,
        cgst: cgst,
        sgst: sgst,
        igst: igst
      }
    end)
  end

  # The return's Unique Quantity Codes for the units the app offers. Anything
  # it does not recognise is reported as OTH (others), as the portal expects.
  @uqc %{
    "nos" => "NOS",
    "pcs" => "PCS",
    "box" => "BOX",
    "set" => "SET",
    "pack" => "PAC",
    "kg" => "KGS",
    "g" => "GMS",
    "ltr" => "LTR",
    "mtr" => "MTR",
    "sqft" => "SQF"
  }

  @doc "The GSTR-1 UQC for a unit of measure."
  def uqc(nil), do: "NOS"
  def uqc(uom), do: Map.get(@uqc, uom |> String.trim() |> String.downcase(), "OTH")

  defp split(tax, true), do: {zero(), zero(), tax}

  defp split(tax, false) do
    cgst = tax |> Decimal.div(2) |> Decimal.round(2)
    {cgst, Decimal.sub(tax, cgst), zero()}
  end

  # One row per invoice per tax rate, which is the grain of B2B and B2CL.
  defp rate_rows(%Invoice{} = invoice) do
    invoice
    |> line_rows()
    |> Enum.group_by(& &1.rate)
    |> Enum.sort_by(fn {rate, _} -> Decimal.to_float(rate) end)
    |> Enum.map(fn {rate, lines} ->
      %{
        gstin: invoice.customer && invoice.customer.gstin,
        name: (invoice.customer && invoice.customer.name) || "Counter sale",
        invoice_no: invoice.invoice_no,
        date: invoice.date,
        desk: invoice.store_node_id,
        value: invoice.grand_total,
        pos: pos_label(place_of_supply(invoice)),
        reverse_charge: invoice.reverse_charge,
        rate: rate,
        taxable: sum(lines, & &1.taxable),
        igst: sum(lines, & &1.igst),
        cgst: sum(lines, & &1.cgst),
        sgst: sum(lines, & &1.sgst)
      }
    end)
  end

  defp b2cs_rows(invoices) do
    invoices
    |> Enum.flat_map(fn invoice ->
      pos = pos_label(place_of_supply(invoice))
      type = if inter_state?(invoice), do: "Inter-state", else: "Intra-state"
      Enum.map(line_rows(invoice), &Map.merge(&1, %{pos: pos, type: type}))
    end)
    |> Enum.group_by(&{&1.pos, &1.type, &1.rate})
    |> Enum.map(fn {{pos, type, rate}, lines} ->
      %{
        pos: pos,
        type: type,
        rate: rate,
        taxable: sum(lines, & &1.taxable),
        igst: sum(lines, & &1.igst),
        cgst: sum(lines, & &1.cgst),
        sgst: sum(lines, & &1.sgst)
      }
    end)
    |> Enum.sort_by(&{&1.pos, &1.type, Decimal.to_float(&1.rate)})
  end

  defp credit_row(%CreditNote{} = note) do
    invoice = note.original_invoice

    %{
      gstin: invoice.customer && invoice.customer.gstin,
      name: (invoice.customer && invoice.customer.name) || "Counter sale",
      note_no: note.credit_note_no,
      date: note.date,
      invoice_no: invoice.invoice_no,
      invoice_date: invoice.date,
      pos: pos_label(place_of_supply(invoice)),
      value: note.grand_total,
      taxable: note.subtotal,
      igst: note.igst,
      cgst: note.cgst,
      sgst: note.sgst,
      reason: note.reason
    }
  end

  defp hsn_rows(invoices, kind) do
    invoices
    |> Enum.flat_map(&line_rows/1)
    |> Enum.group_by(&{&1.hsn, &1.uom, &1.rate})
    |> Enum.map(fn {{hsn, uom, rate}, lines} ->
      %{
        kind: kind,
        hsn: hsn || "Missing",
        description:
          lines
          |> Enum.map(& &1.description)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()
          |> Enum.take(2)
          |> Enum.join(", "),
        uom: uom,
        qty: sum(lines, & &1.qty),
        rate: rate,
        taxable: sum(lines, & &1.taxable),
        igst: sum(lines, & &1.igst),
        cgst: sum(lines, & &1.cgst),
        sgst: sum(lines, & &1.sgst)
      }
    end)
    |> Enum.sort_by(&{&1.hsn, Decimal.to_float(&1.rate)})
  end

  # Lines Rule 46 cannot be satisfied for until their item gets a code.
  defp missing_hsn(invoices) do
    invoices
    |> Enum.flat_map(&line_rows/1)
    |> Enum.filter(&is_nil(&1.hsn))
    |> Enum.map(
      &%{invoice_no: &1.invoice.invoice_no, desk: &1.invoice.store_node_id, item: &1.description}
    )
    |> Enum.uniq()
  end

  ## Summary and documents

  # Month by month, stored header figures only.
  defp summary(invoices, credit_notes) do
    billed = Enum.group_by(invoices, &month/1)
    credited = Enum.group_by(credit_notes, &month/1)

    billed
    |> Map.keys()
    |> Enum.concat(Map.keys(credited))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn month ->
      inv = Map.get(billed, month, [])
      cn = Map.get(credited, month, [])

      fields =
        Map.new([:subtotal, :cgst, :sgst, :igst], fn field ->
          {field, Decimal.sub(sum(inv, &Map.get(&1, field)), sum(cn, &Map.get(&1, field)))}
        end)

      %{
        month: month,
        invoices: length(inv),
        credit_notes: length(cn),
        taxable: fields.subtotal,
        cgst: fields.cgst,
        sgst: fields.sgst,
        igst: fields.igst,
        tax: fields.cgst |> Decimal.add(fields.sgst) |> Decimal.add(fields.igst),
        value: Decimal.sub(sum(inv, & &1.grand_total), sum(cn, & &1.grand_total))
      }
    end)
  end

  defp month(%{date: date}), do: Calendar.strftime(date, "%Y-%m")

  defp documents_issued(invoices, credit_notes) do
    series(invoices, "Invoices for outward supply", & &1.invoice_no) ++
      series(credit_notes, "Credit notes", & &1.credit_note_no)
  end

  defp series(documents, nature, number) do
    documents
    |> Enum.group_by(& &1.store_node_id)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {desk, docs} ->
      numbers = docs |> Enum.map(number) |> Enum.sort()

      %{
        nature: nature,
        desk: desk,
        from_no: List.first(numbers),
        to_no: List.last(numbers),
        total: length(numbers),
        cancelled: 0
      }
    end)
  end

  ## Tables, for the page and the CSV

  @doc """
  A section as a plain table: `%{columns: [{label, kind}], rows: [[value]]}`.

  `kind` is `:text`, `:money`, `:number`, `:rate` or `:date`, so the page can
  format and align a cell and the CSV can write the raw value.
  """
  def table(report, "summary") do
    %{
      columns: [
        {"Month", :text},
        {"Invoices", :number},
        {"Credit notes", :number},
        {"Taxable value", :money},
        {"CGST", :money},
        {"SGST/UTGST", :money},
        {"IGST", :money},
        {"Total tax", :money},
        {"Net value", :money}
      ],
      rows:
        Enum.map(report.summary, fn r ->
          [r.month, r.invoices, r.credit_notes, r.taxable, r.cgst, r.sgst, r.igst, r.tax, r.value]
        end)
    }
  end

  def table(report, section) when section in ["b2b", "b2cl"] do
    %{
      columns: [
        {"GSTIN of recipient", :text},
        {"Receiver name", :text},
        {"Invoice number", :text},
        {"Invoice date", :date},
        {"Desk", :text},
        {"Invoice value", :money},
        {"Place of supply", :text},
        {"Reverse charge", :text},
        {"Rate", :rate},
        {"Taxable value", :money},
        {"IGST", :money},
        {"CGST", :money},
        {"SGST/UTGST", :money}
      ],
      rows:
        Enum.map(Map.fetch!(report, String.to_existing_atom(section)), fn r ->
          [
            r.gstin || "",
            r.name,
            r.invoice_no,
            r.date,
            r.desk,
            r.value,
            r.pos,
            if(r.reverse_charge, do: "Y", else: "N"),
            r.rate,
            r.taxable,
            r.igst,
            r.cgst,
            r.sgst
          ]
        end)
    }
  end

  def table(report, "b2cs") do
    %{
      columns: [
        {"Type", :text},
        {"Place of supply", :text},
        {"Rate", :rate},
        {"Taxable value", :money},
        {"IGST", :money},
        {"CGST", :money},
        {"SGST/UTGST", :money}
      ],
      rows:
        Enum.map(report.b2cs, fn r ->
          [r.type, r.pos, r.rate, r.taxable, r.igst, r.cgst, r.sgst]
        end)
    }
  end

  def table(report, section) when section in ["cdnr", "cdnur"] do
    %{
      columns: [
        {"GSTIN of recipient", :text},
        {"Receiver name", :text},
        {"Note number", :text},
        {"Note date", :date},
        {"Original invoice", :text},
        {"Invoice date", :date},
        {"Place of supply", :text},
        {"Note value", :money},
        {"Taxable value", :money},
        {"IGST", :money},
        {"CGST", :money},
        {"SGST/UTGST", :money},
        {"Reason", :text}
      ],
      rows:
        Enum.map(Map.fetch!(report, String.to_existing_atom(section)), fn r ->
          [
            r.gstin || "",
            r.name,
            r.note_no,
            r.date,
            r.invoice_no,
            r.invoice_date,
            r.pos,
            r.value,
            r.taxable,
            r.igst,
            r.cgst,
            r.sgst,
            r.reason || ""
          ]
        end)
    }
  end

  def table(report, "hsn") do
    %{
      columns: [
        {"Supply", :text},
        {"HSN/SAC", :text},
        {"Description", :text},
        {"UQC", :text},
        {"Total quantity", :number},
        {"Rate", :rate},
        {"Taxable value", :money},
        {"IGST", :money},
        {"CGST", :money},
        {"SGST/UTGST", :money}
      ],
      rows:
        Enum.map(report.hsn, fn r ->
          [r.kind, r.hsn, r.description, r.uom, r.qty, r.rate, r.taxable, r.igst, r.cgst, r.sgst]
        end)
    }
  end

  def table(report, "docs") do
    %{
      columns: [
        {"Nature of document", :text},
        {"Desk / series", :text},
        {"Sr. no. from", :text},
        {"Sr. no. to", :text},
        {"Total number", :number},
        {"Cancelled", :number},
        {"Net issued", :number}
      ],
      rows:
        Enum.map(report.docs, fn r ->
          [r.nature, r.desk, r.from_no, r.to_no, r.total, r.cancelled, r.total - r.cancelled]
        end)
    }
  end

  @doc """
  A section as CSV text (RFC 4180, CRLF line ends, a UTF-8 BOM so Excel reads
  the rupee sign and Indian names correctly). Amounts are plain numbers — no
  currency sign, no grouping — so a spreadsheet can sum them.
  """
  def csv(report, section) do
    %{columns: columns, rows: rows} = table(report, section)

    lines =
      [
        Enum.map(columns, &elem(&1, 0))
        | Enum.map(rows, fn row -> Enum.map(row, &csv_value/1) end)
      ]
      |> Enum.map(fn cells -> Enum.map_join(cells, ",", &csv_escape/1) end)

    ["﻿", Enum.intersperse(lines, "\r\n"), "\r\n"]
    |> IO.iodata_to_binary()
  end

  defp csv_value(%Decimal{} = d), do: Decimal.to_string(d, :normal)
  defp csv_value(%Date{} = d), do: Calendar.strftime(d, "%d-%m-%Y")
  defp csv_value(nil), do: ""
  defp csv_value(value), do: to_string(value)

  defp csv_escape(value) do
    # A leading = + - @ would be run as a formula by a spreadsheet; a name or a
    # reason typed by a desk is not to be trusted with that.
    value =
      if String.match?(value, ~r/^[=+\-@\t\r]/) and not String.match?(value, ~r/^-?\d+(\.\d+)?$/),
        do: "'" <> value,
        else: value

    if String.contains?(value, [",", "\"", "\n", "\r"]),
      do: "\"" <> String.replace(value, "\"", "\"\"") <> "\"",
      else: value
  end

  ## Helpers

  defp invoice_tax(invoice),
    do: invoice.cgst |> Decimal.add(invoice.sgst) |> Decimal.add(invoice.igst)

  defp sum(rows, fun),
    do: Enum.reduce(rows, Decimal.new("0.00"), &Decimal.add(&2, to_decimal(fun.(&1))))

  defp to_decimal(nil), do: Decimal.new("0.00")
  defp to_decimal(%Decimal{} = d), do: d
  defp to_decimal(n) when is_integer(n), do: Decimal.new(n)

  defp zero, do: Decimal.new("0.00")

  defp positive?(%Decimal{} = d), do: Decimal.gt?(d, 0)
  defp positive?(_), do: false

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: value
end
