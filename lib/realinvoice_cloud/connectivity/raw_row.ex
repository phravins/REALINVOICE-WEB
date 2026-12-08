defmodule RealinvoiceCloud.Connectivity.RawRow do
  @moduledoc """
  A desk row from a table this server does not model yet — payments, stock
  movements, purchases, quotations, price lists — kept as sent
  (`sync_raw_rows`), so nothing a desk records is lost, and so catalogue-class
  ones (price lists, quotations) can be relayed to the other desks.
  """
  use Ecto.Schema

  schema "sync_raw_rows" do
    field :table_name, :string
    field :uid, Ecto.UUID
    belongs_to :node, RealinvoiceCloud.Connectivity.Node
    field :updated_at_ms, :integer
    field :origin_node, :string
    field :payload, :map, redact: true

    timestamps(type: :utc_datetime)
  end
end
