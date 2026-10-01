defmodule RealinvoiceCloudWeb.FormatWordsTest do
  use ExUnit.Case, async: true

  import RealinvoiceCloudWeb.Format

  defp words(value), do: amount_in_words(Decimal.new(value))

  test "small amounts" do
    assert words("0") == "Rupees Zero Only"
    assert words("1") == "Rupees One Only"
    assert words("15") == "Rupees Fifteen Only"
    assert words("21") == "Rupees Twenty-One Only"
    assert words("90") == "Rupees Ninety Only"
  end

  test "hundreds and thousands" do
    assert words("100") == "Rupees One Hundred Only"
    assert words("105") == "Rupees One Hundred Five Only"
    assert words("1005") == "Rupees One Thousand Five Only"
    assert words("24308") == "Rupees Twenty-Four Thousand Three Hundred Eight Only"
  end

  test "lakhs and crores, the Indian way" do
    assert words("100000") == "Rupees One Lakh Only"

    assert words("1234567") ==
             "Rupees Twelve Lakh Thirty-Four Thousand Five Hundred Sixty-Seven Only"

    assert words("10000000") == "Rupees One Crore Only"
  end

  test "more than ninety-nine crore is still spelt out" do
    assert words("12345678901") ==
             "Rupees One Thousand Two Hundred Thirty-Four Crore Fifty-Six Lakh " <>
               "Seventy-Eight Thousand Nine Hundred One Only"
  end

  test "paise" do
    assert words("0.50") == "Fifty Paise Only"
    assert words("150000.50") == "Rupees One Lakh Fifty Thousand and Fifty Paise Only"
    assert words("10.05") == "Rupees Ten and Five Paise Only"
  end

  test "rounds to the paisa, so the words agree with money/1" do
    assert words("99.999") == "Rupees One Hundred Only"
    assert money(Decimal.new("99.999")) == "₹100.00"
  end

  test "a negative amount, and nil" do
    assert words("-500") == "Minus Rupees Five Hundred Only"
    assert amount_in_words(nil) == nil
    assert amount_in_words(42) == "Rupees Forty-Two Only"
  end
end
