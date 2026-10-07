defmodule RealinvoiceCloud.Purchases.VendorPayment do
  @moduledoc """
  Money paid to a vendor, allocated across their bills. `tds_amount` is tax
  deducted at source and deposited for the vendor; it settles the bill just as
  the payment does.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @modes ~w(Bank UPI Cheque Cash Card)
  def modes, do: @modes

  schema "vendor_payments" do
    field :number, :string
    field :date, :date
    belongs_to :vendor, RealinvoiceCloud.Purchases.Vendor
    field :mode, :string
    field :reference, :string
    field :amount, :decimal
    field :tds_amount, :decimal, default: Decimal.new("0.00")
    field :notes, :string
    field :status, :string, default: "active"
    field :cancelled_at, :utc_datetime
    field :cancel_reason, :string
    field :created_by, :string

    has_many :allocations, RealinvoiceCloud.Purchases.PaymentAllocation, on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  def changeset(payment, attrs) do
    payment
    |> cast(attrs, [
      :number,
      :date,
      :vendor_id,
      :mode,
      :reference,
      :amount,
      :tds_amount,
      :notes,
      :created_by
    ])
    |> cast_assoc(:allocations)
    |> validate_required([:number, :date, :vendor_id, :mode, :amount])
    |> validate_inclusion(:mode, @modes)
    |> validate_number(:amount, greater_than: 0)
    |> validate_number(:tds_amount, greater_than_or_equal_to: 0)
    |> validate_length(:reference, max: 80)
    |> assoc_constraint(:vendor)
    |> unique_constraint(:number)
  end
end
