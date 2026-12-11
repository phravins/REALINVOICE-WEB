defmodule RealinvoiceCloud.Repo.Migrations.PostDeskPaymentsAsReceipts do
  @moduledoc """
  Lets a payment taken at a till become a receipt here.

  Until now desk `payments` were filed verbatim in `sync_raw_rows` and never
  posted, so money collected at the counter did not reduce what this office
  showed the customer owing — and the desk was told its batch had been
  "applied". An office chasing a customer who has already paid.

  Three columns, each for a question the office could not otherwise answer:

    * `uid` — the desk payment's own global id. A desk resends a whole batch on
      any non-2xx, so without something to key on, one payment would become two
      receipts and the customer's balance would go wrong in the other
      direction.
    * `node_id` — which till took the money. Null for a receipt entered here.
    * `posted_after_lock` — a desk cannot know this office's period lock and
      must not be refused for it, so the row is taken and flagged, exactly as
      a desk invoice already is.
  """
  use Ecto.Migration

  def change do
    alter table(:receipts) do
      add :uid, :uuid
      add :node_id, references(:nodes, on_delete: :nilify_all)
      add :posted_after_lock, :boolean, null: false, default: false
    end

    # Partial, because every receipt entered in this office has no uid and they
    # must not collide with each other.
    create unique_index(:receipts, [:uid], where: "uid IS NOT NULL")
    create index(:receipts, [:node_id])
  end
end
