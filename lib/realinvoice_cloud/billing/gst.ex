defmodule RealinvoiceCloud.Billing.Gst do
  @moduledoc """
  GST arithmetic for invoices raised **in this app**.

  The cloud never computes a *desk's* figures: a synced invoice is stored
  exactly as the desk sent it, and `RealinvoiceCloud.Billing.Invoice` says why.
  An invoice raised in the back office has no desk behind it, so something has
  to add up its lines — that something is this module, and only this module, so
  there is one place to read when a figure is questioned.

  The rules are the ones the desks apply:

    * a line's taxable value is `qty × rate`, less any discount percentage,
      rounded to the paisa — the discount comes off before tax, which is what
      makes it a discount rather than a rebate
    * its tax is `line_total × tax_rate / 100`, rounded to the paisa, so the
      rounding happens per line rather than once at the end — the same order the
      desk uses, which is what keeps a cloud invoice and a desk invoice for the
      same basket agreeing to the last paisa
    * a sale within the home state is CGST + SGST, half each — CGST rounded to
      the paisa and SGST taking the remainder, so the two always add back to the
      tax exactly; anywhere else is IGST. Never both.
    * a counter sale — no customer, so no recorded place of supply — is billed
      where it stands, which is intra-state
  """

  alias RealinvoiceCloud.Billing.Customer

  @home_state "Tamil Nadu"

  @doc """
  The state these books are kept in. Everything else is an inter-state sale.
  """
  def home_state, do: Application.get_env(:realinvoice_cloud, :home_state, @home_state)

  @doc """
  Totals a list of lines for a place of supply.

  Each line is a map with `:qty`, `:rate` and `:tax_rate` (anything
  `Decimal.new/1` accepts). Returns the five figures an invoice stores, plus the
  per-line totals, so a caller can persist exactly what was shown on screen
  rather than computing it a second time and hoping the two agree.
  """
  def totals(lines, place_of_supply \\ nil) do
    priced = Enum.map(lines, &price_line/1)

    subtotal = sum(priced, & &1.line_total)
    tax_total = sum(priced, & &1.tax)
    discount_total = sum(priced, & &1.discount_amount)

    {cgst, sgst, igst} = split(tax_total, place_of_supply)
    {grand_total, round_off} = round_to_rupee(Decimal.add(subtotal, tax_total))

    %{
      lines: priced,
      subtotal: subtotal,
      discount_total: discount_total,
      cgst: cgst,
      sgst: sgst,
      igst: igst,
      tax_total: tax_total,
      round_off: round_off,
      grand_total: grand_total
    }
  end

  @doc """
  Rounds an invoice total to the nearest rupee, half up, the way Indian
  invoices are settled. Returns `{rounded_total, round_off}`, where
  `round_off` is what was added (negative when rounded down) — printed on the
  invoice as its own line so the arithmetic stays visible.

  The tax figures themselves are never rounded to the rupee: CGST/SGST/IGST
  stay exact to the paisa and only the payable amount moves. Switch off with
  `config :realinvoice_cloud, :round_off_to_rupee, false`.
  """
  def round_to_rupee(%Decimal{} = total) do
    if Application.get_env(:realinvoice_cloud, :round_off_to_rupee, true) do
      rounded = total |> Decimal.round(0, :half_up) |> Decimal.round(2)
      {rounded, Decimal.sub(rounded, money(total))}
    else
      {money(total), Decimal.new("0.00")}
    end
  end

  @doc """
  The HSN-wise tax summary of a set of **stored** lines.

  Groups by HSN/SAC and rate, taking each line's stored taxable value
  (`line_total`) and deriving its tax the same way `price_line/1` does. Returns
  `%{rows: [...], tax_total: decimal}`.

  This is a breakdown, not a restatement: for a desk's invoice the caller must
  compare `tax_total` with the tax the desk stored and only show the derived
  amounts when the two agree.
  """
  def hsn_summary(lines, place_of_supply) do
    intra? = intra_state?(place_of_supply)

    rows =
      lines
      |> Enum.group_by(fn line -> {line_hsn(line), decimal(line.tax_rate)} end)
      |> Enum.map(fn {{hsn, rate}, group} ->
        taxable = sum(group, &decimal(&1.line_total))

        tax =
          sum(
            group,
            &(&1.line_total |> decimal() |> Decimal.mult(rate) |> Decimal.div(100) |> money())
          )

        {cgst, sgst, igst} = if intra?, do: halves(tax), else: {zero(), zero(), tax}

        %{
          hsn_sac: hsn,
          tax_rate: rate,
          taxable: taxable,
          cgst: cgst,
          sgst: sgst,
          igst: igst,
          tax: tax
        }
      end)
      |> Enum.sort_by(&{&1.hsn_sac || "", Decimal.to_float(&1.tax_rate)})

    %{rows: rows, tax_total: sum(rows, & &1.tax), intra_state?: intra?}
  end

  @doc """
  The HSN/SAC a line was billed under: its own copy, else its item's.
  """
  def line_hsn(%{hsn_sac: hsn}) when is_binary(hsn) and hsn != "", do: hsn
  def line_hsn(%{item: %{hsn_sac: hsn}}) when is_binary(hsn) and hsn != "", do: hsn
  def line_hsn(_line), do: nil

  defp halves(tax) do
    cgst = tax |> Decimal.div(2) |> money()
    {cgst, Decimal.sub(tax, cgst), zero()}
  end

  defp zero, do: Decimal.new("0.00")

  @doc """
  Prices one line: its taxable value and the tax on it.
  """
  def price_line(line) do
    qty = decimal(field(line, :qty))
    rate = decimal(field(line, :rate))
    tax_rate = decimal(field(line, :tax_rate))
    discount = decimal(field(line, :discount))

    gross = Decimal.mult(qty, rate)
    discount_off = gross |> Decimal.mult(discount) |> Decimal.div(100)

    # Rounded once, at the end, so a fractional discount on a fractional quantity
    # does not lose a paisa to an intermediate rounding.
    line_total = gross |> Decimal.sub(discount_off) |> money()

    tax =
      line_total
      |> Decimal.mult(tax_rate)
      |> Decimal.div(100)
      |> money()

    %{
      qty: qty,
      rate: rate,
      tax_rate: tax_rate,
      discount: discount,
      line_total: line_total,
      tax: tax,
      discount_amount: Decimal.sub(money(gross), line_total)
    }
  end

  # Lines arrive as atom-keyed maps from Elixir callers and string-keyed ones
  # from forms; read whichever is present.
  defp field(line, key) do
    case Map.fetch(line, key) do
      {:ok, value} when not is_nil(value) -> value
      _ -> Map.get(line, Atom.to_string(key))
    end
  end

  @doc """
  Whether a sale to this place of supply is taxed as intra-state.
  """
  def intra_state?(nil), do: true
  def intra_state?(%Customer{place_of_supply: place}), do: intra_state?(place)
  def intra_state?(""), do: true

  def intra_state?(place) when is_binary(place) do
    String.downcase(String.trim(place)) == String.downcase(home_state())
  end

  # The two halves have to add up to the total exactly, so SGST takes the
  # remainder rather than both halves being rounded independently.
  defp split(tax_total, place_of_supply) do
    if intra_state?(place_of_supply) do
      halves(tax_total)
    else
      {zero(), zero(), tax_total}
    end
  end

  defp sum(rows, fun) do
    Enum.reduce(rows, Decimal.new("0.00"), fn row, acc -> Decimal.add(acc, fun.(row)) end)
  end

  defp money(%Decimal{} = amount), do: Decimal.round(amount, 2)

  defp decimal(nil), do: Decimal.new(0)
  defp decimal(%Decimal{} = value), do: value
  defp decimal(value) when is_integer(value), do: Decimal.new(value)
  defp decimal(value) when is_float(value), do: Decimal.from_float(value)

  defp decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {decimal, ""} -> decimal
      _ -> Decimal.new(0)
    end
  end
end
