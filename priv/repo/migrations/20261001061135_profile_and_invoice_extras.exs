defmodule RealinvoiceCloud.Repo.Migrations.ProfileAndInvoiceExtras do
  use Ecto.Migration

  def change do
    # What a person shows on their profile. All optional: an account with none of
    # it still has a generated banner and initials, so the page never looks empty.
    alter table(:users) do
      add :name, :string
      add :job_title, :string
      add :phone, :string
      add :avatar_path, :string
      # Bumped by "Shuffle banner". The banner itself is never stored — it is
      # regenerated from (user id, seed) every time, so there is nothing to keep
      # in step and nothing to migrate if the generator changes.
      add :banner_seed, :integer, null: false, default: 0
    end

    # Who recorded a customer in the back office. A label, like
    # invoices.created_by: desk-synced customers simply have none.
    alter table(:customers) do
      add :created_by, :string
    end

    # The fields a full invoice carries beyond what a till needs to send. All
    # nullable, so every synced invoice means what it always meant and ingest is
    # free to send them or not.
    alter table(:invoices) do
      add :due_date, :date
      add :reference_no, :string
      add :notes, :text
    end

    # Overdue is a question asked of the whole table, so the date it filters on is
    # worth an index.
    create index(:invoices, [:due_date])

    # A percentage off the line, taken before tax. Defaults to zero so every
    # existing line keeps its meaning.
    alter table(:invoice_lines) do
      add :discount, :decimal, precision: 5, scale: 2, null: false, default: 0
    end
  end
end
