defmodule RealinvoiceCloud.Purchases.PaymentAllocation do
  @moduledoc "The part of a vendor payment that settles one purchase bill."
  use Ecto.Schema

  import Ecto.Changeset

  schema "payment_allocations" do
    belongs_to :vendor_payment, RealinvoiceCloud.Purchases.VendorPayment
    belongs_to :purchase_bill, RealinvoiceCloud.Purchases.PurchaseBill
    field :amount, :decimal

    timestamps(type: :utc_datetime)
  end

  def changeset(allocation, attrs) do
    allocation
    |> cast(attrs, [:purchase_bill_id, :amount])
    |> validate_required([:purchase_bill_id, :amount])
    |> validate_number(:amount, greater_than: 0)
    |> assoc_constraint(:purchase_bill)
  end
end
