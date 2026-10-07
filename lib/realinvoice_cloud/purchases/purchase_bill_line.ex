defmodule RealinvoiceCloud.Purchases.PurchaseBillLine do
  @moduledoc "One line of a vendor's bill, under an expense category."
  use Ecto.Schema

  import Ecto.Changeset

  schema "purchase_bill_lines" do
    belongs_to :purchase_bill, RealinvoiceCloud.Purchases.PurchaseBill
    belongs_to :category, RealinvoiceCloud.Purchases.ExpenseCategory
    belongs_to :item, RealinvoiceCloud.Catalogue.Item

    field :description, :string
    field :hsn_sac, :string
    field :qty, :decimal
    field :rate, :decimal
    field :tax_rate, :decimal
    field :line_total, :decimal

    timestamps(type: :utc_datetime)
  end

  def changeset(line, attrs) do
    line
    |> cast(attrs, [
      :category_id,
      :item_id,
      :description,
      :hsn_sac,
      :qty,
      :rate,
      :tax_rate,
      :line_total
    ])
    |> update_change(:hsn_sac, &RealinvoiceCloud.Catalogue.Item.normalise_hsn/1)
    |> validate_required([:category_id, :description, :qty, :rate, :tax_rate, :line_total])
    |> validate_length(:description, max: 255)
    |> RealinvoiceCloud.Catalogue.Item.validate_hsn_sac()
    |> validate_number(:qty, greater_than: 0)
    |> validate_number(:rate, greater_than_or_equal_to: 0)
    |> validate_number(:tax_rate, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> assoc_constraint(:category)
  end
end
