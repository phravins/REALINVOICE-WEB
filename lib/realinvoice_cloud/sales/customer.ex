defmodule RealinvoiceCloud.Sales.Customer do
  @moduledoc """
  A customer as recorded on a billing desk.

  Customers are per-desk records: the same walk-in customer billed at two desks
  arrives here as two rows, each carrying the `store_node_id` it came from. The
  cloud does not try to merge them — deciding when two desk records are the same
  customer is a reconciliation question, not a storage one.
  """
  use Ecto.Schema

  import Ecto.Changeset

  # 2 digit state code, 5 letter PAN prefix, 4 digits, 1 letter, 1 entity digit
  # or letter, a literal Z, then a checksum character.
  @gstin_format ~r/^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/

  schema "customers" do
    field :name, :string
    field :gstin, :string
    field :place_of_supply, :string
    field :mobile, :string

    # Billing address — a mandatory particular of a tax invoice (Rule 46).
    field :address, :string
    field :pan, :string
    field :email, :string
    field :credit_days, :integer
    # Kept for the desktop app, which has a credit limit per customer.
    field :credit_limit, :decimal
    field :store_node_id, :string

    # Who recorded this customer in the back office (an email, like
    # invoices.created_by). Desk-synced customers have none.
    field :created_by, :string

    # Identity of a synced row: the desk it came from, plus the id that desk
    # generated for it. Unique together — see the migration.
    belongs_to :node, RealinvoiceCloud.Connectivity.Node
    field :client_id, :string

    # Two-way sync identity and clock (RealinvoiceCloud.Connectivity.Journal):
    # the uid every copy of this row shares, and the stamp the merge compares.
    # Set by the journal and desk ingest only, never cast.
    field :uid, Ecto.UUID, autogenerate: true
    field :updated_at_ms, :integer, default: 0
    field :origin_node, :string, default: "CLOUD"

    has_many :invoices, RealinvoiceCloud.Sales.Invoice

    timestamps(type: :utc_datetime)
  end

  @doc """
  Validates a customer record.

  Mirrors the validation the desktop app's core crate applies before a customer
  can be saved, so a row that would be rejected there is rejected here too.
  """
  def changeset(customer, attrs) do
    customer
    |> cast(attrs, [
      :name,
      :gstin,
      :place_of_supply,
      :mobile,
      :address,
      :pan,
      :email,
      :credit_days,
      :credit_limit,
      :store_node_id,
      :created_by,
      :client_id,
      :node_id
    ])
    |> update_change(:gstin, &normalise_gstin/1)
    |> validate_required([:name, :store_node_id])
    |> validate_length(:name, max: 160)
    |> validate_length(:place_of_supply, max: 80)
    |> validate_length(:mobile, max: 20)
    |> validate_length(:address, max: 500)
    |> update_change(:pan, &(&1 |> String.trim() |> String.upcase()))
    |> validate_format(:pan, ~r/^[A-Z]{5}[0-9]{4}[A-Z]$/, message: "is not a valid PAN")
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/, message: "is not an email address")
    |> validate_number(:credit_days, greater_than_or_equal_to: 0, less_than_or_equal_to: 365)
    |> validate_number(:credit_limit, greater_than_or_equal_to: 0)
    |> validate_format(:gstin, @gstin_format, message: "is not a valid GSTIN")
    |> unique_constraint([:node_id, :client_id])
  end

  @doc """
  The stricter checks applied to a customer typed in the back office.

  On top of `changeset/2`, the GSTIN's check digit has to be right. Only office
  writes go through this: a desk's record is the desk's, and ingest must not
  start rejecting rows the desk has already billed against.
  """
  def office_changeset(customer, attrs) do
    changeset = changeset(customer, attrs)

    # A GSTIN that is not even the right shape already says so; the checksum
    # only has something useful to add about one that is.
    if Keyword.has_key?(changeset.errors, :gstin) do
      changeset
    else
      validate_change(changeset, :gstin, fn :gstin, gstin ->
        if RealinvoiceCloud.Gst.Gstin.valid?(gstin),
          do: [],
          else: [gstin: "has a check digit that does not match — re-check the GSTIN"]
      end)
    end
  end

  defp normalise_gstin(nil), do: nil
  defp normalise_gstin(gstin), do: gstin |> String.trim() |> String.upcase()
end
