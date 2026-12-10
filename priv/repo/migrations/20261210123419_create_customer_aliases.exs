defmodule RealinvoiceCloud.Repo.Migrations.CreateCustomerAliases do
  @moduledoc """
  The uids of customers the owner merged into another (`Sales.merge_customers/3`).

  A till that billed the merged-away record keeps naming it by its uid. The alias
  is how those bills still land on the customer that was kept, instead of waiting
  for a record that no longer exists.
  """
  use Ecto.Migration

  def change do
    create table(:customer_aliases) do
      add :old_uid, :uuid, null: false
      add :customer_id, references(:customers, on_delete: :delete_all), null: false
      add :old_name, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:customer_aliases, [:old_uid])
    create index(:customer_aliases, [:customer_id])
  end
end
