defmodule RealinvoiceCloud.Company.NumberSeries do
  @moduledoc """
  How the office numbers each kind of document it raises.

  A number is `prefix`, then the financial-year label and a `/` when
  `include_fy` is set, then the running number padded to `padding` digits —
  e.g. `RI/26-27/0001`. With the year in the number the series restarts every
  1 April, which is what Rule 46(b) asks of a tax invoice.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias RealinvoiceCloud.Company.FinancialYear

  @doc_types ~w(sales_invoice credit_note receipt vendor_payment purchase_bill)

  @defaults %{
    "sales_invoice" => "RI/",
    "credit_note" => "CN/",
    "receipt" => "RC/",
    "vendor_payment" => "VP/",
    "purchase_bill" => "PB/"
  }

  @labels %{
    "sales_invoice" => "Sales invoice",
    "credit_note" => "Credit note",
    "receipt" => "Customer receipt",
    "vendor_payment" => "Vendor payment",
    "purchase_bill" => "Purchase bill (internal ref)"
  }

  # Rule 46(b) and 53 cap a tax invoice or credit note number at 16 characters.
  @gst_documents ~w(sales_invoice credit_note)
  @max_gst_length 16

  schema "number_series" do
    field :doc_type, :string
    field :prefix, :string
    field :padding, :integer, default: 4
    field :include_fy, :boolean, default: true

    timestamps(type: :utc_datetime)
  end

  def doc_types, do: @doc_types
  def label(doc_type), do: Map.fetch!(@labels, doc_type)

  @doc "The built-in series for a document type, used until the owner edits it."
  def default(doc_type) when doc_type in @doc_types,
    do: %__MODULE__{doc_type: doc_type, prefix: Map.fetch!(@defaults, doc_type)}

  def changeset(series, attrs) do
    series
    |> cast(attrs, [:prefix, :padding, :include_fy])
    |> update_change(:prefix, &(&1 |> String.trim() |> String.upcase()))
    |> validate_required([:doc_type, :prefix, :padding])
    |> validate_format(:prefix, ~r|^[A-Z0-9][A-Z0-9/\-]{0,7}$|,
      message: "use 1–8 letters, digits, / or -"
    )
    |> validate_number(:padding, greater_than_or_equal_to: 3, less_than_or_equal_to: 6)
    |> validate_gst_length()
    |> unique_constraint(:doc_type)
  end

  defp validate_gst_length(changeset) do
    series = apply_changes(changeset)

    if series.doc_type in @gst_documents and
         String.length(format(series, ~D[2099-04-01], 1)) > @max_gst_length do
      add_error(changeset, :prefix, "makes the number longer than 16 characters (Rule 46)")
    else
      changeset
    end
  end

  @doc "The part of a number before the running count, for `date`."
  def base(%__MODULE__{prefix: prefix, include_fy: true}, date),
    do: prefix <> FinancialYear.label(date) <> "/"

  def base(%__MODULE__{prefix: prefix}, _date), do: prefix

  @doc "A complete number: `format(series, ~D[2026-10-07], 4)` → `\"RI/26-27/0004\"`."
  def format(%__MODULE__{padding: padding} = series, date, n),
    do: base(series, date) <> String.pad_leading(Integer.to_string(n), padding, "0")
end
