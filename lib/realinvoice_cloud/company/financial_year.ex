defmodule RealinvoiceCloud.Company.FinancialYear do
  @moduledoc """
  India's financial year, 1 April to 31 March — both the date arithmetic and
  the stored record of each year (open, or closed and therefore locked).

  GST returns, document numbering (Rule 46(b): a serial number "unique for a
  financial year") and period locking all key off it.
  """
  use Ecto.Schema

  schema "financial_years" do
    field :label, :string
    field :starts_on, :date
    field :ends_on, :date
    field :status, :string, default: "open"
    field :closed_at, :utc_datetime
    field :closed_by, :string

    timestamps(type: :utc_datetime)
  end

  @doc """
  The 1 April that opens the financial year `date` falls in.

      iex> start_of(~D[2026-03-31])
      ~D[2025-04-01]

      iex> start_of(~D[2026-04-01])
      ~D[2026-04-01]
  """
  def start_of(%Date{year: year, month: month}) when month >= 4, do: Date.new!(year, 4, 1)
  def start_of(%Date{year: year}), do: Date.new!(year - 1, 4, 1)

  @doc "The 31 March that closes the financial year `date` falls in."
  def end_of(%Date{} = date), do: Date.new!(start_of(date).year + 1, 3, 31)

  @doc """
  The short label used in document numbers: `"26-27"` for FY 2026–27.

      iex> label(~D[2026-10-07])
      "26-27"

      iex> label(~D[2027-01-15])
      "26-27"
  """
  def label(%Date{} = date) do
    first = start_of(date).year
    "#{two_digits(first)}-#{two_digits(first + 1)}"
  end

  @doc "The long form for headings: `\"FY 2026-27\"`."
  def name(%Date{} = date) do
    first = start_of(date).year
    "FY #{first}-#{two_digits(first + 1)}"
  end

  @doc "A new, open record for the year `date` falls in."
  def build(%Date{} = date) do
    first = start_of(date)

    %__MODULE__{
      label: "#{first.year}-#{two_digits(first.year + 1)}",
      starts_on: first,
      ends_on: end_of(date),
      status: "open"
    }
  end

  defp two_digits(year), do: year |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
end
