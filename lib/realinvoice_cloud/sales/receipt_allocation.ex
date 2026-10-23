defmodule RealinvoiceCloud.Sales.ReceiptAllocation do
  @moduledoc "The part of a receipt that settles one invoice."
  use Ecto.Schema

  import Ecto.Changeset

  schema "receipt_allocations" do
    belongs_to :receipt, RealinvoiceCloud.Sales.Receipt
    belongs_to :invoice, RealinvoiceCloud.Sales.Invoice
    field :amount, :decimal

    timestamps(type: :utc_datetime)
  end

  def changeset(allocation, attrs) do
    allocation
    |> cast(attrs, [:invoice_id, :amount])
    |> validate_required([:invoice_id, :amount])
    |> validate_number(:amount, greater_than: 0)
    |> assoc_constraint(:invoice)
  end
end
