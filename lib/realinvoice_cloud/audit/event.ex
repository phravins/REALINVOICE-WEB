defmodule RealinvoiceCloud.Audit.Event do
  @moduledoc """
  One entry in the audit trail. Append-only: nothing updates or deletes these.
  """
  use Ecto.Schema

  schema "audit_events" do
    belongs_to :actor, RealinvoiceCloud.Accounts.User
    field :actor_label, :string
    field :action, :string
    field :entity_type, :string
    field :entity_id, :string
    field :summary, :string
    field :changes, :map, default: %{}
    field :ip, :string
    field :user_agent, :string

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
