defmodule RealinvoiceCloud.Connectivity.InboxRow do
  @moduledoc """
  A row a desk pushed, as it arrived (`sync_inbox`).

  Keyed by the desk's own queue id, which makes a retried batch harmless. It
  also maps the desk's local row id to the row's uid, which is how an invoice
  that names its customer by the desk's local id finds the customer here. A row
  that cannot be applied yet (an invoice whose lines are still in the desk's
  queue) waits here as `pending`.

  Statuses: `applied`, `kept` (ours was newer), `duplicate` (we already had
  it), `pending`, `refused` (with the reason in `detail`).
  """
  use Ecto.Schema

  @statuses ~w(applied kept duplicate pending refused)
  def statuses, do: @statuses

  schema "sync_inbox" do
    belongs_to :node, RealinvoiceCloud.Connectivity.Node
    field :queue_id, :integer
    field :table_name, :string
    field :row_id, :integer
    field :uid, Ecto.UUID
    field :op, :string
    field :updated_at_ms, :integer
    field :payload, :map, redact: true
    field :status, :string
    field :detail, :string

    timestamps(type: :utc_datetime)
  end
end
