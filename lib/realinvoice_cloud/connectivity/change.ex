defmodule RealinvoiceCloud.Connectivity.Change do
  @moduledoc """
  One entry in the sync journal desks pull from (`sync_changes`).

  An entry names a row (`table_name`, `uid`) and what happened to it; the row
  itself is rendered when it is pulled, so a desk always receives the current
  version with its current stamp. `origin_node_id` is the desk that wrote it
  (nil for the office), which is never sent its own change back.
  `audience_node_id` limits an entry to one desk; nil means every desk.
  """
  use Ecto.Schema

  @primary_key {:server_seq, :id, autogenerate: true}

  schema "sync_changes" do
    field :table_name, :string
    field :uid, Ecto.UUID
    field :op, :string
    belongs_to :origin_node, RealinvoiceCloud.Connectivity.Node
    belongs_to :audience_node, RealinvoiceCloud.Connectivity.Node

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
