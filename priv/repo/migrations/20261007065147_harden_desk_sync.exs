defmodule RealinvoiceCloud.Repo.Migrations.HardenDeskSync do
  use Ecto.Migration

  def change do
    alter table(:nodes) do
      # Existing desks were registered before signing existed; they keep
      # working as "legacy" until the owner switches each one to "signed".
      add :signing_mode, :string, null: false, default: "legacy"
      add :signing_secret_encrypted, :binary
      add :token_expires_at, :utc_datetime
      add :rotated_at, :utc_datetime
      # The credentials in use before the last rotation, honoured until
      # previous_valid_until so a desk can be updated without downtime.
      add :previous_token_hash, :binary
      add :previous_signing_secret_encrypted, :binary
      add :previous_valid_until, :utc_datetime
    end

    create index(:nodes, [:previous_token_hash])

    create table(:sync_nonces) do
      add :node_id, references(:nodes, on_delete: :delete_all), null: false
      add :nonce, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:sync_nonces, [:node_id, :nonce])
    create index(:sync_nonces, [:inserted_at])
  end
end
