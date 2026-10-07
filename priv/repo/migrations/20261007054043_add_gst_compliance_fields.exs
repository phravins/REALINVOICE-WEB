defmodule RealinvoiceCloud.Repo.Migrations.AddGstComplianceFields do
  use Ecto.Migration

  # What Rule 46 of the CGST Rules asks a tax invoice to carry beyond what the
  # tables already held. Every column is nullable or defaulted, so each synced
  # row keeps its meaning and desks are free to start sending them later.
  def change do
    # HSN (goods) or SAC (services) code: 4, 6 or 8 digits.
    alter table(:items) do
      add :hsn_sac, :string, size: 8
    end

    # Copied onto the line when it is billed, like the rate: re-classifying an
    # item later must not rewrite an invoice already issued.
    alter table(:invoice_lines) do
      add :hsn_sac, :string, size: 8
    end

    # The recipient's address is a mandatory particular on a tax invoice.
    alter table(:customers) do
      add :address, :text
    end

    alter table(:invoices) do
      # Whether the recipient pays the tax under reverse charge (Section 9(3)/(4)).
      add :reverse_charge, :boolean, null: false, default: false
      # What the grand total moved by when it was rounded to the rupee. Zero for
      # every existing invoice, which was never rounded.
      add :round_off, :decimal, precision: 12, scale: 2, null: false, default: 0
    end

    # The GST reports group by HSN across a whole period.
    create index(:invoice_lines, [:hsn_sac])
  end
end
