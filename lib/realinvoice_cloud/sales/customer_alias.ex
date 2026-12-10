defmodule RealinvoiceCloud.Sales.CustomerAlias do
  @moduledoc """
  A uid that now means another customer: the record was merged into
  `customer_id` (see `RealinvoiceCloud.Sales.merge_customers/3`).
  """
  use Ecto.Schema

  schema "customer_aliases" do
    field :old_uid, Ecto.UUID
    field :old_name, :string
    belongs_to :customer, RealinvoiceCloud.Sales.Customer

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
