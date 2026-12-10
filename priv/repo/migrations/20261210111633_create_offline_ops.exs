defmodule RealinvoiceCloud.Repo.Migrations.CreateOfflineOps do
  @moduledoc """
  Writes a browser made while offline and replayed through
  `RealinvoiceCloud.Offline.apply_ops/2` (see docs/OFFLINE.md).

  One row per operation, keyed by the user and the operation id the browser
  generated. It makes a replay harmless (the stored outcome is returned and
  nothing is written twice), and it is how a later operation finds a record an
  earlier one created offline — only among the same user's operations.
  """
  use Ecto.Migration

  def change do
    create table(:offline_ops) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :op_id, :uuid, null: false
      add :kind, :string, null: false
      # applied | rejected | conflict
      add :status, :string, null: false
      add :record_type, :string
      add :record_id, :bigint
      add :error, :map

      timestamps(type: :utc_datetime)
    end

    create unique_index(:offline_ops, [:user_id, :op_id])
  end
end
