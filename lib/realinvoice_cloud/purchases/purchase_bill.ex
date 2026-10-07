defmodule RealinvoiceCloud.Purchases.PurchaseBill do
  @moduledoc """
  A bill received from a vendor, entered so the business knows what it owes
  and what input GST it can claim.

  `reference` is the office's own number for it; `bill_no` is the vendor's.
  The same vendor bill number cannot be entered twice in one financial year
  (`bill_key` is its normalised form), which is the commonest way input tax
  gets claimed twice.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @amounts [:subtotal, :cgst, :sgst, :igst, :round_off, :grand_total]

  schema "purchase_bills" do
    belongs_to :vendor, RealinvoiceCloud.Purchases.Vendor
    field :reference, :string
    field :bill_no, :string
    field :bill_key, :string
    field :bill_date, :date
    field :fy_start, :date
    field :due_date, :date
    field :place_of_supply, :string
    field :reverse_charge, :boolean, default: false
    field :itc_eligible, :boolean, default: true
    field :notes, :string

    field :subtotal, :decimal
    field :cgst, :decimal
    field :sgst, :decimal
    field :igst, :decimal
    field :round_off, :decimal, default: Decimal.new("0.00")
    field :grand_total, :decimal

    field :status, :string, default: "open"
    field :cancelled_at, :utc_datetime
    field :cancel_reason, :string
    field :created_by, :string

    field :paid_total, :decimal, virtual: true, default: Decimal.new("0.00")

    has_many :lines, RealinvoiceCloud.Purchases.PurchaseBillLine, on_replace: :delete
    has_many :attachments, RealinvoiceCloud.Documents.Attachment

    timestamps(type: :utc_datetime)
  end

  def changeset(bill, attrs) do
    bill
    |> cast(attrs, [
      :vendor_id,
      :reference,
      :bill_no,
      :bill_date,
      :fy_start,
      :due_date,
      :place_of_supply,
      :reverse_charge,
      :itc_eligible,
      :notes,
      :created_by | @amounts
    ])
    |> update_change(:bill_no, &String.trim/1)
    |> put_bill_key()
    |> cast_assoc(:lines, required: true, required_message: "add at least one line")
    |> validate_required([:vendor_id, :reference, :bill_no, :bill_date, :fy_start | @amounts])
    |> validate_length(:bill_no, max: 40)
    |> validate_length(:notes, max: 2000)
    |> validate_due_date()
    |> assoc_constraint(:vendor)
    |> unique_constraint(:reference)
    |> unique_constraint(:bill_no,
      name: :purchase_bills_vendor_bill_no_index,
      message: "is already entered for this vendor in this financial year"
    )
  end

  defp put_bill_key(changeset) do
    case get_field(changeset, :bill_no) do
      nil -> changeset
      no -> put_change(changeset, :bill_key, no |> String.upcase() |> String.replace(~r/\s+/, ""))
    end
  end

  defp validate_due_date(changeset) do
    date = get_field(changeset, :bill_date)
    due = get_field(changeset, :due_date)

    if date && due && Date.compare(due, date) == :lt,
      do: add_error(changeset, :due_date, "cannot be before the bill date"),
      else: changeset
  end
end
