defmodule RealinvoiceCloud.Sales.Invoice do
  @moduledoc """
  An invoice issued at a billing desk.

  ## How the totals fit together

    * each line's `line_total` is its taxable value (quantity × rate, pre-tax)
    * `subtotal` is the sum of the line totals
    * `cgst` + `sgst` carry the tax on an intra-state sale, `igst` on an
      inter-state one — one pair or the other, never both
    * `grand_total` is `subtotal` plus whichever tax applies

  **The cloud does not compute any of this.** The desk is the authority on what
  it charged a customer, so these figures are stored exactly as sent. The
  validations here are integrity checks (present, non-negative, not both tax
  regimes at once), not a reimplementation of the desk's GST arithmetic. Office
  invoices are priced by `RealinvoiceCloud.Gst.Tax` before they get here.

  `invoice_no` is unique per `store_node_id`, not globally: every desk numbers
  its own invoices. The back office's own series runs per Indian financial year
  (`RI/26-27/0001`), as Rule 46(b) requires — see `RealinvoiceCloud.Sales.next_invoice_no/2`.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @amount_fields [:subtotal, :cgst, :sgst, :igst, :grand_total]

  schema "invoices" do
    field :invoice_no, :string
    field :date, :date

    belongs_to :customer, RealinvoiceCloud.Sales.Customer

    field :subtotal, :decimal
    field :cgst, :decimal
    field :sgst, :decimal
    field :igst, :decimal
    field :grand_total, :decimal

    # What `grand_total` moved by when it was rounded to the rupee — already
    # included in it. Zero for a desk that does not round.
    field :round_off, :decimal, default: Decimal.new("0.00")

    # Whether tax on this supply is payable by the recipient under reverse
    # charge. Rule 46 requires the invoice to say so either way.
    field :reverse_charge, :boolean, default: false

    field :payment_type, :string
    field :store_node_id, :string

    # "issued" or "cancelled". Set only by Sales.cancel_invoice/3, never cast.
    field :status, :string, default: "issued"
    field :cancelled_at, :utc_datetime
    field :cancel_reason, :string
    # A desk invoice that arrived dated inside a locked period.
    field :posted_after_lock, :boolean, default: false

    # The fields a full invoice carries beyond what a till needs to send. A
    # synced invoice usually has none of them; nothing here requires them.
    field :due_date, :date
    field :reference_no, :string
    field :notes, :string

    # A label sent by the desk (the cashier's name or local id). The cloud has
    # no local user accounts to resolve it against, so it is stored verbatim.
    field :created_by, :string
    belongs_to :node, RealinvoiceCloud.Connectivity.Node
    field :client_id, :string

    # Two-way sync identity and clock (RealinvoiceCloud.Connectivity.Journal):
    # the uid every copy of this row shares, and the stamp the merge compares.
    # Set by the journal and desk ingest only, never cast.
    field :uid, Ecto.UUID, autogenerate: true
    field :updated_at_ms, :integer, default: 0
    field :origin_node, :string, default: "CLOUD"

    has_many :lines, RealinvoiceCloud.Sales.InvoiceLine, on_replace: :delete
    has_many :credit_notes, RealinvoiceCloud.Sales.CreditNote, foreign_key: :original_invoice_id

    # Filled in by the list and detail queries so a page can show what has been
    # credited without a query per row. Not columns: they are derived, and
    # storing them would be one more thing to keep in step with reality.
    field :credit_note_count, :integer, virtual: true, default: 0
    field :credited_total, :decimal, virtual: true, default: Decimal.new("0.00")

    timestamps(type: :utc_datetime)
  end

  @doc """
  Validates an invoice and its lines.

  Pass `lines` in `attrs` to insert an invoice with its lines in one
  transaction; the lines are validated by
  `RealinvoiceCloud.Sales.InvoiceLine.changeset/2`.
  """
  def changeset(invoice, attrs) do
    invoice
    |> cast(attrs, [
      :invoice_no,
      :date,
      :customer_id,
      :payment_type,
      :store_node_id,
      :created_by,
      :client_id,
      :node_id,
      :due_date,
      :reference_no,
      :notes,
      :round_off,
      :reverse_charge | @amount_fields
    ])
    |> cast_assoc(:lines, required: true)
    |> validate_required([:invoice_no, :date, :payment_type, :store_node_id | @amount_fields])
    |> validate_length(:invoice_no, max: 60)
    |> validate_length(:payment_type, max: 40)
    |> validate_length(:created_by, max: 120)
    |> validate_length(:reference_no, max: 80)
    |> validate_length(:notes, max: 2000)
    |> validate_due_date()
    |> validate_amounts()
    # Rounding to the rupee never moves a total by more than 50 paise.
    |> validate_number(:round_off, greater_than_or_equal_to: -1, less_than_or_equal_to: 1)
    |> validate_single_tax_regime()
    |> assoc_constraint(:customer)
    |> unique_constraint([:store_node_id, :invoice_no],
      message: "already exists for this billing desk"
    )
    |> unique_constraint([:node_id, :client_id])
  end

  # An invoice due before it was issued is a typo, not a term of business.
  defp validate_due_date(changeset) do
    date = get_field(changeset, :date)
    due = get_field(changeset, :due_date)

    if date && due && Date.compare(due, date) == :lt do
      add_error(changeset, :due_date, "cannot be before the invoice date")
    else
      changeset
    end
  end

  defp validate_amounts(changeset) do
    Enum.reduce(@amount_fields, changeset, fn field, acc ->
      validate_number(acc, field, greater_than_or_equal_to: 0)
    end)
  end

  # A sale is either intra-state (CGST + SGST) or inter-state (IGST). Both at
  # once means the desk sent something incoherent, and storing it would quietly
  # corrupt every tax report built on top of it later.
  defp validate_single_tax_regime(changeset) do
    igst = get_field(changeset, :igst) || Decimal.new(0)
    cgst = get_field(changeset, :cgst) || Decimal.new(0)
    sgst = get_field(changeset, :sgst) || Decimal.new(0)

    intra_state? = Decimal.gt?(cgst, 0) or Decimal.gt?(sgst, 0)

    if Decimal.gt?(igst, 0) and intra_state? do
      add_error(changeset, :igst, "cannot be charged alongside CGST or SGST")
    else
      changeset
    end
  end
end
