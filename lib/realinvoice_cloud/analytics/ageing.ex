defmodule RealinvoiceCloud.Analytics.Ageing do
  @moduledoc """
  Buckets an amount owed by how far past its due date it is — the shared rule
  for receivables and payables.
  """

  @buckets [
    {:current, "Not yet due"},
    {:d30, "1–30 days"},
    {:d60, "31–60 days"},
    {:d90, "61–90 days"},
    {:over90, "Over 90 days"}
  ]

  def buckets, do: @buckets

  @doc "Days past due (0 when not yet due) and its bucket."
  def classify(%Date{} = due, %Date{} = as_of) do
    days = max(Date.diff(as_of, due), 0)

    bucket =
      cond do
        days == 0 -> :current
        days <= 30 -> :d30
        days <= 60 -> :d60
        days <= 90 -> :d90
        true -> :over90
      end

    {days, bucket}
  end

  @doc "Sums rows' `:outstanding` into each bucket, plus `:total`."
  def totals(rows) do
    zero = Map.new(@buckets, fn {key, _} -> {key, Decimal.new("0.00")} end)

    rows
    |> Enum.reduce(Map.put(zero, :total, Decimal.new("0.00")), fn row, acc ->
      acc
      |> Map.update!(row.bucket, &Decimal.add(&1, row.outstanding))
      |> Map.update!(:total, &Decimal.add(&1, row.outstanding))
    end)
  end
end
