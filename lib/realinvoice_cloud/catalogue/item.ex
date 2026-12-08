defmodule RealinvoiceCloud.Catalogue.Item do
  @moduledoc """
  A catalogue entry on a billing desk.

  `item_code` is assigned by the desk, so it is unique per `store_node_id`
  rather than globally — the same code on two desks is two separate items.
  """
  use Ecto.Schema

  import Ecto.Changeset

  schema "items" do
    field :item_code, :string
    field :description, :string
    field :rate, :decimal
    field :tax_rate, :decimal
    field :uom, :string
    # The desktop app's barcode, kept so syncing does not lose it.
    field :barcode, :string

    # HSN (goods) or SAC (services) classification. Optional here because a desk
    # may not send one; the back office requires it on its own items — see
    # `RealinvoiceCloud.Sales.create_item/1`.
    field :hsn_sac, :string
    field :kind, :string, default: "goods"
    field :store_node_id, :string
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
  Validates a catalogue item.

  A rate may be zero (a free or bundled line is legitimate), but never negative,
  and a tax rate has to be a real GST percentage.
  """
  def changeset(item, attrs) do
    item
    |> cast(attrs, [
      :item_code,
      :description,
      :rate,
      :tax_rate,
      :uom,
      :barcode,
      :hsn_sac,
      :kind,
      :store_node_id,
      :client_id,
      :node_id
    ])
    |> update_change(:hsn_sac, &normalise_hsn/1)
    |> validate_required([:item_code, :rate, :tax_rate, :store_node_id])
    |> validate_hsn_sac()
    |> validate_inclusion(:kind, ~w(goods service))
    |> validate_length(:item_code, max: 60)
    |> validate_length(:description, max: 255)
    |> validate_length(:uom, max: 20)
    |> validate_length(:barcode, max: 64)
    |> validate_number(:rate, greater_than_or_equal_to: 0)
    |> validate_number(:tax_rate, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> unique_constraint([:store_node_id, :item_code],
      message: "already exists on this billing desk"
    )
    |> unique_constraint([:node_id, :client_id])
  end

  @hsn_format ~r/^[0-9]{4}([0-9]{2}){0,2}$/

  @doc """
  Checks an HSN/SAC code is 4, 6 or 8 digits — the lengths the GST
  notifications allow. Shared with invoice lines, which carry a copy.
  """
  def validate_hsn_sac(changeset) do
    validate_format(changeset, :hsn_sac, @hsn_format, message: "must be 4, 6 or 8 digits")
  end

  @doc false
  def normalise_hsn(nil), do: nil

  def normalise_hsn(code) when is_binary(code) do
    case String.replace(code, ~r/\s+/, "") do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
