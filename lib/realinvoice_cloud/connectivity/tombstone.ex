defmodule RealinvoiceCloud.Connectivity.Tombstone do
  @moduledoc """
  A deletion, remembered with its stamp so that a stale copy of the row — from
  a desk that was offline when it was deleted — loses to it instead of bringing
  it back (`sync_tombstones`).
  """
  use Ecto.Schema

  schema "sync_tombstones" do
    field :table_name, :string
    field :uid, Ecto.UUID
    field :deleted_at_ms, :integer
    field :origin_node, :string
    field :reason, :string

    timestamps(type: :utc_datetime)
  end
end
