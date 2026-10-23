defmodule RealinvoiceCloud.Exports.Csv do
  @moduledoc """
  CSV for accountants' spreadsheets: RFC 4180 quoting, CRLF line ends, and a
  UTF-8 byte-order mark so Excel reads the rupee sign and Indian names.

  Amounts are plain numbers (no currency sign, no grouping) so they sum, and
  dates are DD-MM-YYYY. Any text cell starting with `=`, `+`, `-`, `@`, tab or
  carriage return is prefixed with `'` — a customer name typed at a desk must
  never run as a spreadsheet formula.
  """

  @bom "﻿"

  @doc "Encodes `%{columns: [{label, kind}], rows: [[value]]}` as CSV text."
  def encode(%{columns: columns, rows: rows}) do
    lines =
      [Enum.map(columns, &elem(&1, 0)) | Enum.map(rows, fn row -> Enum.map(row, &value/1) end)]
      |> Enum.map(fn cells -> Enum.map_join(cells, ",", &escape/1) end)

    IO.iodata_to_binary([@bom, Enum.intersperse(lines, "\r\n"), "\r\n"])
  end

  defp value(%Decimal{} = d), do: Decimal.to_string(d, :normal)
  defp value(%Date{} = d), do: Calendar.strftime(d, "%d-%m-%Y")
  defp value(%DateTime{} = d), do: Calendar.strftime(d, "%d-%m-%Y %H:%M")
  defp value(nil), do: ""
  defp value(true), do: "Y"
  defp value(false), do: "N"
  defp value(other), do: to_string(other)

  defp escape(text) do
    text =
      if String.match?(text, ~r/^[=+\-@\t\r]/) and not String.match?(text, ~r/^-?\d+(\.\d+)?$/),
        do: "'" <> text,
        else: text

    if String.contains?(text, [",", "\"", "\n", "\r"]),
      do: "\"" <> String.replace(text, "\"", "\"\"") <> "\"",
      else: text
  end
end
