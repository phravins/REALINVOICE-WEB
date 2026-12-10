defmodule RealinvoiceCloud.Offline.Op do
  @moduledoc """
  One write a browser made while offline and replayed here
  (`offline_ops`). Only operations that took effect are kept: they make a
  replay harmless, and they are how a later operation finds the record an
  earlier one created — among the same user's operations only.
  """
  use Ecto.Schema

  schema "offline_ops" do
    belongs_to :user, RealinvoiceCloud.Accounts.User
    field :op_id, Ecto.UUID
    field :kind, :string
    field :status, :string
    field :record_type, :string
    field :record_id, :integer
    field :error, :map

    timestamps(type: :utc_datetime)
  end
end
