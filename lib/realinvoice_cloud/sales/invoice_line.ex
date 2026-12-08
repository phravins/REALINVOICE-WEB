defmodule RealinvoiceCloud.Sales.InvoiceLine do
  @moduledoc """
  One line of an invoice.

  `rate` and `tax_rate` are copied onto the line rather than read from the item,
  because they are what was actually charged: repricing an item later must not
  retrospectively change an invoice that has already been issued.

  `line_total` is the taxable value of the line — quantity × rate, less any
  `discount` percentage, before tax. See `RealinvoiceCloud.Sales.Invoice` for
  how the totals fit together.
  """
  use Ecto.Schema

  import Ecto.Changeset

  schema "invoice_lines" do
    belongs_to :invoice, RealinvoiceCloud.Sales.Invoice
    belongs_to :item, RealinvoiceCloud.Catalogue.Item

    field :qty, :decimal
    field :rate, :decimal
    field :tax_rate, :decimal

    # A percentage off this line, taken before tax. `line_total` is already net
    # of it; the field is kept so the invoice can show what was given away.
    field :discount, :decimal, default: Decimal.new("0.00")

    field :line_total, :decimal

    # The item's HSN/SAC as it stood when billed — copied, like the rate, so a
    # later re-classification never rewrites an issued invoice.
    field :hsn_sac, :string
    belongs_to :node, RealinvoiceCloud.Connectivity.Node
    field :client_id, :string

    # Two-way sync identity and clock (RealinvoiceCloud.Connectivity.Journal):
    # the uid every copy of this row shares, and the stamp the merge compares.
    # Set by the journal and desk ingest only, never cast.
    field :uid, Ecto.UUID, autogenerate: true
    field :updated_at_ms, :integer, default: 0
    field :origin_node, :string, default: "CLOUD"

    timestamps(type: :utc_datetime)
  end

  @doc """
  Validates an invoice line.

  A line with a zero or negative quantity is not a line, so that is rejected
  outright; a zero rate is allowed for a free or bundled item.
  """
  def changeset(line, attrs) do
    line
    |> cast(attrs, [
      :item_id,
      :qty,
      :rate,
      :tax_rate,
      :discount,
      :line_total,
      :hsn_sac,
      :client_id,
      :node_id
    ])
    |> update_change(:hsn_sac, &RealinvoiceCloud.Catalogue.Item.normalise_hsn/1)
    |> validate_required([:item_id, :qty, :rate, :tax_rate, :line_total])
    |> RealinvoiceCloud.Catalogue.Item.validate_hsn_sac()
    |> validate_number(:qty, greater_than: 0)
    |> validate_number(:rate, greater_than_or_equal_to: 0)
    |> validate_number(:tax_rate, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_number(:discount, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_number(:line_total, greater_than_or_equal_to: 0)
    |> assoc_constraint(:item)
    |> unique_constraint([:node_id, :client_id])
  end
end
