defmodule RealinvoiceCloud.Sales.Receipt do
  @moduledoc """
  Money received from a customer, allocated across their invoices. Anything not
  allocated stays on account as an advance. `tds_amount` is the tax the
  customer deducted at source; it settles the invoice just as cash does.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @modes ~w(Cash UPI Bank Cheque Card)
  def modes, do: @modes

  schema "receipts" do
    field :number, :string
    field :date, :date
    belongs_to :customer, RealinvoiceCloud.Sales.Customer
    field :mode, :string
    field :reference, :string
    field :amount, :decimal
    field :tds_amount, :decimal, default: Decimal.new("0.00")
    field :notes, :string
    field :status, :string, default: "active"
    field :cancelled_at, :utc_datetime
    field :cancel_reason, :string
    field :created_by, :string

    # Set only on a receipt that came from a till. `uid` is the desk payment's
    # own global id and is what stops a resent batch posting the money twice;
    # `node_id` is which till took it; `posted_after_lock` records that it was
    # dated inside a locked period, which a desk cannot know about and must not
    # be refused for.
    field :uid, Ecto.UUID
    field :node_id, :id
    field :posted_after_lock, :boolean, default: false

    has_many :allocations, RealinvoiceCloud.Sales.ReceiptAllocation, on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  def changeset(receipt, attrs) do
    receipt
    |> cast(attrs, [
      :number,
      :date,
      :customer_id,
      :mode,
      :reference,
      :amount,
      :tds_amount,
      :notes,
      :created_by
    ])
    |> cast_assoc(:allocations)
    |> validate_required([:number, :date, :customer_id, :mode, :amount])
    |> validate_inclusion(:mode, @modes)
    |> validate_number(:amount, greater_than: 0)
    |> validate_number(:tds_amount, greater_than_or_equal_to: 0)
    |> validate_length(:reference, max: 80)
    |> assoc_constraint(:customer)
    |> unique_constraint(:number)
  end
end
