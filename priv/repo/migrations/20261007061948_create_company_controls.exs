defmodule RealinvoiceCloud.Repo.Migrations.CreateCompanyControls do
  use Ecto.Migration

  def change do
    create table(:company_profiles) do
      add :legal_name, :string, null: false
      add :trade_name, :string
      add :address, :text
      add :state, :string
      add :gstin, :string, size: 15
      add :pan, :string, size: 10
      add :phone, :string
      add :email, :string
      add :bank_name, :string
      add :bank_account, :string
      add :ifsc, :string, size: 11
      add :upi_id, :string
      add :invoice_terms, :text
      add :books_locked_until, :date

      timestamps(type: :utc_datetime)
    end

    create table(:financial_years) do
      add :label, :string, null: false
      add :starts_on, :date, null: false
      add :ends_on, :date, null: false
      add :status, :string, null: false, default: "open"
      add :closed_at, :utc_datetime
      add :closed_by, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:financial_years, [:starts_on])

    create table(:number_series) do
      add :doc_type, :string, null: false
      add :prefix, :string, null: false
      add :padding, :integer, null: false, default: 4
      add :include_fy, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:number_series, [:doc_type])

    create table(:audit_events) do
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :actor_label, :string, null: false
      add :action, :string, null: false
      add :entity_type, :string
      add :entity_id, :string
      add :summary, :string
      add :changes, :map, null: false, default: %{}
      add :ip, :string
      add :user_agent, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:audit_events, [:inserted_at])
    create index(:audit_events, [:entity_type, :entity_id])
    create index(:audit_events, [:actor_id])

    alter table(:users) do
      add :active, :boolean, null: false, default: true

      modify :role, :string,
        null: false,
        default: "billing",
        from: {:string, null: false, default: "staff"}
    end

    # "staff" did day-to-day sales work; it becomes the billing role.
    execute "UPDATE users SET role = 'billing' WHERE role = 'staff'",
            "UPDATE users SET role = 'staff' WHERE role IN ('billing', 'purchase', 'accountant')"

    # A tax invoice is cancelled, never deleted: the number stays used and the
    # cancellation is reported in GSTR-1 table 13.
    alter table(:invoices) do
      add :status, :string, null: false, default: "issued"
      add :cancelled_at, :utc_datetime
      add :cancel_reason, :string
      add :posted_after_lock, :boolean, null: false, default: false
    end

    create index(:invoices, [:status])
  end
end
