defmodule RealinvoiceCloud.Gst.Position do
  @moduledoc """
  The approximate GST position, month by month: tax on sales against tax on
  purchases. An estimate for the owner, not a return.

    * **GST on sales** — CGST, SGST and IGST on issued invoices, less what
      credit notes reversed (each on its own date). Stored figures only.
    * **GST on purchases** — tax on open purchase bills marked as eligible for
      input tax credit. Reverse-charge bills are left out here and appear under
      **reverse charge payable**: that tax is paid in cash first and only then
      claimed back.
    * **Approximate GST payable** = sales GST + reverse charge − purchase GST.
      Negative means more credit than liability for the month.

  It ignores what only the GST portal knows (GSTR-2B matching, carried-forward
  credit, interest), which is why every screen calls it approximate.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Purchases.PurchaseBill
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales.CreditNote
  alias RealinvoiceCloud.Sales.Invoice

  @heads [:cgst, :sgst, :igst]

  @doc """
  One row per month between `from` and `to`, plus a `:total` row. Each row has
  `:output`, `:input`, `:rcm` (maps of the three heads plus `:total`) and
  `:payable`. Options: `:node` restricts sales to one desk.
  """
  def monthly(%Date{} = from, %Date{} = to, opts \\ []) do
    node = opts[:node]

    sales = sum_by_month(issued_invoices(node), :date, from, to)
    credits = sum_by_month(credit_notes(node), :date, from, to)
    input = sum_by_month(itc_bills(false), :bill_date, from, to)
    rcm = sum_by_month(itc_bills(true), :bill_date, from, to)

    months =
      [sales, credits, input, rcm]
      |> Enum.flat_map(&Map.keys/1)
      |> Enum.uniq()
      |> Enum.sort()

    rows =
      Enum.map(months, fn month ->
        output =
          subtract(Map.get(sales, month, zero_heads()), Map.get(credits, month, zero_heads()))

        build_row(
          month,
          output,
          Map.get(input, month, zero_heads()),
          Map.get(rcm, month, zero_heads())
        )
      end)

    total =
      build_row(
        "Total",
        rows |> Enum.map(& &1.output) |> add_all(),
        rows |> Enum.map(& &1.input) |> add_all(),
        rows |> Enum.map(& &1.rcm) |> add_all()
      )

    %{rows: rows, total: total}
  end

  defp build_row(month, output, input, rcm) do
    output = with_total(output)
    input = with_total(input)
    rcm = with_total(rcm)

    %{
      month: month,
      output: output,
      input: input,
      rcm: rcm,
      payable: output.total |> Decimal.add(rcm.total) |> Decimal.sub(input.total)
    }
  end

  defp issued_invoices(nil), do: where(Invoice, [i], i.status == "issued")

  defp issued_invoices(node),
    do: where(Invoice, [i], i.status == "issued" and i.store_node_id == ^node)

  defp credit_notes(nil), do: CreditNote
  defp credit_notes(node), do: where(CreditNote, [c], c.store_node_id == ^node)

  defp itc_bills(reverse_charge?) do
    where(
      PurchaseBill,
      [b],
      b.status == "open" and b.itc_eligible and b.reverse_charge == ^reverse_charge?
    )
  end

  defp sum_by_month(query, date_field, from, to) do
    query
    |> where([d], field(d, ^date_field) >= ^from and field(d, ^date_field) <= ^to)
    |> group_by([d], fragment("to_char(?, 'YYYY-MM')", field(d, ^date_field)))
    |> select([d], {
      fragment("to_char(?, 'YYYY-MM')", field(d, ^date_field)),
      %{cgst: sum(d.cgst), sgst: sum(d.sgst), igst: sum(d.igst)}
    })
    |> Repo.all()
    |> Map.new(fn {month, heads} ->
      {month, Map.new(heads, fn {k, v} -> {k, v || Decimal.new(0)} end)}
    end)
  end

  defp zero_heads, do: Map.new(@heads, &{&1, Decimal.new("0.00")})

  defp subtract(a, b), do: Map.new(@heads, &{&1, Decimal.sub(a[&1], b[&1])})

  defp add_all(list) do
    Enum.reduce(list, zero_heads(), fn heads, acc ->
      Map.new(@heads, &{&1, Decimal.add(acc[&1], heads[&1])})
    end)
  end

  defp with_total(heads) do
    Map.put(heads, :total, heads.cgst |> Decimal.add(heads.sgst) |> Decimal.add(heads.igst))
  end
end
