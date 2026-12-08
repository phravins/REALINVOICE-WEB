defmodule RealinvoiceCloud.Repo.Migrations.AddTwoWaySync do
  @moduledoc """
  Two-way sync with the desktop app (see docs/SYNC_PROTOCOL.md, "v2").

    * Every synced table gets the desktop's global identity and logical clock:
      `uid` (a UUID shared by every copy of the row), `updated_at_ms` and
      `origin_node` (the stamp the merge compares).
    * `sync_changes` is the journal desks pull from, ordered by `server_seq`.
    * `sync_tombstones` remembers deletions, so a stale copy cannot bring a
      deleted record back.
    * `sync_inbox` is every row a desk pushed, keyed by the desk's queue id. It
      makes a push idempotent, maps the desk's local ids to uids, and holds rows
      that cannot be applied yet (an invoice whose lines are still on the way).
    * `sync_raw_rows` keeps desk tables this server does not model yet
      (payments, stock, purchases, quotations, price lists), so nothing a desk
      sends is lost and catalogue-like ones can be relayed to other desks.
  """
  use Ecto.Migration

  @synced ~w(customers items invoices invoice_lines credit_notes credit_note_lines)a

  def up do
    for table <- @synced do
      alter table(table) do
        add :uid, :uuid, null: false, default: fragment("gen_random_uuid()")
        add :updated_at_ms, :bigint, null: false, default: 0
        add :origin_node, :string, null: false, default: "CLOUD"
      end

      create unique_index(table, [:uid])
    end

    # Fields the desktop keeps and overwrites from a pulled row. Held here so a
    # record relayed through this server does not blank them on another desk.
    alter table(:customers) do
      add :credit_limit, :decimal, precision: 14, scale: 2
    end

    alter table(:items) do
      add :barcode, :string
    end

    # The stamp of an existing row is when it last changed, written by the desk
    # (or the office) it belongs to.
    for table <- ~w(customers items invoices credit_notes) do
      execute """
      UPDATE #{table}
         SET updated_at_ms = (extract(epoch FROM updated_at) * 1000)::bigint,
             origin_node = store_node_id
      """
    end

    execute """
    UPDATE invoice_lines l
       SET updated_at_ms = i.updated_at_ms, origin_node = i.origin_node
      FROM invoices i WHERE i.id = l.invoice_id
    """

    execute """
    UPDATE credit_note_lines l
       SET updated_at_ms = c.updated_at_ms, origin_node = c.origin_node
      FROM credit_notes c WHERE c.id = l.credit_note_id
    """

    create table(:sync_changes, primary_key: false) do
      add :server_seq, :bigserial, primary_key: true
      add :table_name, :string, null: false
      add :uid, :uuid, null: false
      add :op, :string, null: false
      # The desk that wrote it (never sent back to it); nil for the office.
      add :origin_node_id, references(:nodes, on_delete: :nilify_all)
      # Who may pull it: nil for every desk, otherwise that desk only.
      add :audience_node_id, references(:nodes, on_delete: :delete_all)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:sync_changes, [:table_name, :uid])
    create index(:sync_changes, [:audience_node_id, :server_seq])

    create table(:sync_tombstones) do
      add :table_name, :string, null: false
      add :uid, :uuid, null: false
      add :deleted_at_ms, :bigint, null: false
      add :origin_node, :string, null: false
      add :reason, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:sync_tombstones, [:table_name, :uid])

    create table(:sync_inbox) do
      add :node_id, references(:nodes, on_delete: :delete_all), null: false
      add :queue_id, :bigint, null: false
      add :table_name, :string, null: false
      add :row_id, :bigint, null: false
      add :uid, :uuid, null: false
      add :op, :string, null: false
      add :updated_at_ms, :bigint, null: false
      add :payload, :map, null: false, default: %{}
      # applied | kept | duplicate | pending | refused
      add :status, :string, null: false
      add :detail, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:sync_inbox, [:node_id, :queue_id])
    create index(:sync_inbox, [:node_id, :table_name, :row_id])
    create index(:sync_inbox, [:node_id, :status])

    create table(:sync_raw_rows) do
      add :table_name, :string, null: false
      add :uid, :uuid, null: false
      add :node_id, references(:nodes, on_delete: :nilify_all)
      add :updated_at_ms, :bigint, null: false
      add :origin_node, :string, null: false
      add :payload, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create unique_index(:sync_raw_rows, [:table_name, :uid])

    # Everything the office or a desk already holds in the shared catalogue is
    # where a desk's first pull starts.
    for table <- ~w(customers items) do
      execute """
      INSERT INTO sync_changes (table_name, uid, op, origin_node_id, inserted_at)
      SELECT '#{table}', uid, 'upsert', node_id, now() FROM #{table} ORDER BY id
      """
    end
  end

  def down do
    drop table(:sync_raw_rows)
    drop table(:sync_inbox)
    drop table(:sync_tombstones)
    drop table(:sync_changes)

    alter table(:customers), do: remove(:credit_limit)
    alter table(:items), do: remove(:barcode)

    for table <- @synced do
      alter table(table) do
        remove :uid
        remove :updated_at_ms
        remove :origin_node
      end
    end
  end
end
