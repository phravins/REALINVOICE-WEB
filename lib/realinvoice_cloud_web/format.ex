defmodule RealinvoiceCloudWeb.Format do
  @moduledoc """
  Display formatting for billing data.

  Imported into every template by `RealinvoiceCloudWeb.html_helpers/0`.
  """

  @doc """
  Formats an amount as rupees, grouped the Indian way.

  Digits are grouped in a final block of three and then in pairs, so
  1234567.5 reads as `₹12,34,567.50` rather than `₹1,234,567.50`.

      iex> money(Decimal.new("57230.00"))
      "₹57,230.00"

      iex> money(Decimal.new("1234567.5"))
      "₹12,34,567.50"

      iex> money(nil)
      "—"
  """
  def money(nil), do: "—"

  def money(%Decimal{} = amount) do
    negative? = Decimal.negative?(amount)

    [rupees, paise] =
      amount
      |> Decimal.abs()
      |> Decimal.round(2)
      |> Decimal.to_string(:normal)
      |> String.split(".")

    sign = if negative?, do: "-", else: ""

    "#{sign}₹#{group_indian(rupees)}.#{paise}"
  end

  # An empty SUM() comes back as a plain 0 rather than a decimal.
  def money(amount) when is_integer(amount), do: amount |> Decimal.new() |> money()

  @doc """
  An amount in the units Indians read figures in — thousand, lakh, crore — for
  chart axes and tight spaces. Never for a document: use `money/1` there.

      iex> money_short(Decimal.new("192318.76"))
      "₹1.92L"

      iex> money_short(Decimal.new("45000000"))
      "₹4.5Cr"

      iex> money_short(Decimal.new("950"))
      "₹950"
  """
  def money_short(nil), do: "—"
  def money_short(amount) when is_integer(amount), do: money_short(Decimal.new(amount))
  def money_short(amount) when is_float(amount), do: money_short(Decimal.from_float(amount))

  def money_short(%Decimal{} = amount) do
    sign = if Decimal.negative?(amount), do: "-", else: ""
    abs = Decimal.abs(amount)

    body =
      cond do
        Decimal.compare(abs, 10_000_000) != :lt -> scaled(abs, 10_000_000, "Cr")
        Decimal.compare(abs, 100_000) != :lt -> scaled(abs, 100_000, "L")
        Decimal.compare(abs, 1_000) != :lt -> scaled(abs, 1_000, "K")
        true -> abs |> Decimal.round(0) |> Decimal.to_string(:normal)
      end

    "#{sign}₹#{body}"
  end

  defp scaled(amount, unit, suffix) do
    value = Decimal.div(amount, unit)
    places = if Decimal.compare(value, 100) == :lt, do: 2, else: 0

    value
    |> Decimal.round(places)
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
    |> Kernel.<>(suffix)
  end

  @doc """
  Formats a quantity without trailing zeros: `2`, not `2.000`.
  """
  def qty(nil), do: "—"

  def qty(%Decimal{} = quantity) do
    rounded = Decimal.round(quantity, 3)

    if Decimal.equal?(rounded, Decimal.round(rounded, 0)) do
      rounded |> Decimal.round(0) |> Decimal.to_string(:normal)
    else
      rounded |> Decimal.normalize() |> Decimal.to_string(:normal)
    end
  end

  @doc """
  Formats a tax rate as a percentage without trailing zeros: `18%`.
  """
  def percent(nil), do: "—"
  def percent(%Decimal{} = rate), do: qty(rate) <> "%"

  @doc """
  Formats a date as `13 Sep 2026`.
  """
  def date(nil), do: "—"
  def date(%Date{} = date), do: Calendar.strftime(date, "%d %b %Y")

  @doc """
  Formats a UTC timestamp as `13 Sep 2026, 15:37 UTC`.
  """
  def datetime(nil), do: "—"
  def datetime(%DateTime{} = at), do: Calendar.strftime(at, "%d %b %Y, %H:%M UTC")

  @doc """
  How long ago something happened, the way a feed says it: "just now",
  "5 min ago", "3 h ago", "2 days ago", then the date once it is more than a
  week old.
  """
  def ago(at, now \\ DateTime.utc_now())

  def ago(nil, _now), do: "—"

  def ago(%DateTime{} = at, now) do
    seconds = max(DateTime.diff(now, at), 0)

    cond do
      seconds < 60 -> "just now"
      seconds < 3600 -> "#{div(seconds, 60)} min ago"
      seconds < 86_400 -> "#{div(seconds, 3600)} h ago"
      seconds < 2 * 86_400 -> "yesterday"
      seconds < 7 * 86_400 -> "#{div(seconds, 86_400)} days ago"
      true -> date(DateTime.to_date(at))
    end
  end

  @doc """
  Spells an amount out the way an Indian invoice does: thousands, lakhs and
  crores, rupees and then paise.

      iex> amount_in_words(Decimal.new("24308.00"))
      "Rupees Twenty-Four Thousand Three Hundred Eight Only"

      iex> amount_in_words(Decimal.new("150000.50"))
      "Rupees One Lakh Fifty Thousand and Fifty Paise Only"

  Rounded to the paisa first, so the words always agree with `money/1`.
  """
  def amount_in_words(nil), do: nil

  def amount_in_words(%Decimal{} = amount) do
    negative? = Decimal.negative?(amount)

    [rupees, paise] =
      amount
      |> Decimal.abs()
      |> Decimal.round(2)
      |> Decimal.to_string(:normal)
      |> String.split(".")

    rupees = String.to_integer(rupees)
    paise = String.to_integer(paise)

    body =
      case {rupees, paise} do
        {0, 0} -> "Rupees Zero"
        {0, paise} -> "#{spell(paise)} Paise"
        {rupees, 0} -> "Rupees #{spell(rupees)}"
        {rupees, paise} -> "Rupees #{spell(rupees)} and #{spell(paise)} Paise"
      end

    if negative?, do: "Minus #{body} Only", else: "#{body} Only"
  end

  def amount_in_words(amount) when is_integer(amount),
    do: amount |> Decimal.new() |> amount_in_words()

  @ones ~w(Zero One Two Three Four Five Six Seven Eight Nine Ten Eleven Twelve Thirteen
           Fourteen Fifteen Sixteen Seventeen Eighteen Nineteen)
  @tens ~w(_ _ Twenty Thirty Forty Fifty Sixty Seventy Eighty Ninety)

  # Crore, lakh, thousand, hundred — and a crore count above 99 is itself spelt
  # the same way, so ₹1,234 crore reads "One Thousand Two Hundred Thirty-Four
  # Crore" rather than running out of words.
  defp spell(0), do: "Zero"

  defp spell(n) do
    [
      {div(n, 10_000_000), "Crore", &spell/1},
      {rem(div(n, 100_000), 100), "Lakh", &below_hundred/1},
      {rem(div(n, 1000), 100), "Thousand", &below_hundred/1},
      {rem(div(n, 100), 10), "Hundred", &below_hundred/1},
      {rem(n, 100), nil, &below_hundred/1}
    ]
    |> Enum.reject(fn {count, _unit, _speller} -> count == 0 end)
    |> Enum.map_join(" ", fn
      {count, nil, speller} -> speller.(count)
      {count, unit, speller} -> "#{speller.(count)} #{unit}"
    end)
  end

  defp below_hundred(n) when n < 20, do: Enum.at(@ones, n)

  defp below_hundred(n) do
    case {div(n, 10), rem(n, 10)} do
      {tens, 0} -> Enum.at(@tens, tens)
      {tens, ones} -> "#{Enum.at(@tens, tens)}-#{Enum.at(@ones, ones)}"
    end
  end

  # The last three digits form one group; everything above them is grouped in
  # pairs (the lakh/crore convention).
  defp group_indian(digits) do
    case String.length(digits) do
      n when n <= 3 ->
        digits

      n ->
        {head, tail} = String.split_at(digits, n - 3)

        head
        |> String.reverse()
        |> String.to_charlist()
        |> Enum.chunk_every(2)
        |> Enum.map_join(",", &to_string/1)
        |> String.reverse()
        |> Kernel.<>("," <> tail)
    end
  end
end
