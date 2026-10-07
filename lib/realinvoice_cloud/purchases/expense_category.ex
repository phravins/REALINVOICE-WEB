defmodule RealinvoiceCloud.Purchases.ExpenseCategory do
  @moduledoc """
  What a purchase line was for — stock bought for resale, rent, freight — with
  the GST rate it usually carries and whether its input tax can be claimed.
  Blocked credits (Section 17(5): food, motor vehicles, personal use…) are
  categories with `itc_eligible: false`.
  """
  use Ecto.Schema

  import Ecto.Changeset

  schema "expense_categories" do
    field :name, :string
    field :kind, :string, default: "purchase"
    field :default_tax_rate, :decimal, default: Decimal.new(18)
    field :itc_eligible, :boolean, default: true
    field :active, :boolean, default: true

    timestamps(type: :utc_datetime)
  end

  @kinds ~w(purchase expense)
  def kinds, do: @kinds

  def changeset(category, attrs) do
    category
    |> cast(attrs, [:name, :kind, :default_tax_rate, :itc_eligible, :active])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :kind, :default_tax_rate])
    |> validate_length(:name, max: 80)
    |> validate_inclusion(:kind, @kinds)
    |> validate_number(:default_tax_rate, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> unique_constraint(:name, name: :expense_categories_name_index, message: "already exists")
  end
end
