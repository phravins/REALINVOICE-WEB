defmodule RealinvoiceCloud.Repo.Migrations.CreatePurchasesAndReceipts do
  use Ecto.Migration

  def change do
    alter table(:customers) do
      add :pan, :string, size: 10
      add :email, :string
      add :credit_days, :integer
    end

    alter table(:items) do
      add :kind, :string, null: false, default: "goods"
    end

    create table(:vendors) do
      add :name, :string, null: false
      add :gstin, :string, size: 15
      add :pan, :string, size: 10
      add :state, :string
      add :address, :text
      add :phone, :string
      add :email, :string
      add :payment_terms_days, :integer, null: false, default: 30
      add :active, :boolean, null: false, default: true
      add :created_by, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:vendors, [:gstin], where: "gstin IS NOT NULL")
    create index(:vendors, [:name])

    create table(:expense_categories) do
      add :name, :string, null: false
      add :kind, :string, null: false, default: "purchase"
      add :default_tax_rate, :decimal, precision: 5, scale: 2, null: false, default: 18
      add :itc_eligible, :boolean, null: false, default: true
      add :active, :boolean, null: false, default: true

      timestamps(type: :utc_datetime)
    end

    create unique_index(:expense_categories, ["lower(name)"],
             name: :expense_categories_name_index
           )

    create table(:purchase_bills) do
      add :vendor_id, references(:vendors, on_delete: :restrict), null: false
      add :reference, :string, null: false
      add :bill_no, :string, null: false
      add :bill_key, :string, null: false
      add :bill_date, :date, null: false
      add :fy_start, :date, null: false
      add :due_date, :date
      add :place_of_supply, :string
      add :reverse_charge, :boolean, null: false, default: false
      add :itc_eligible, :boolean, null: false, default: true
      add :notes, :text
      add :subtotal, :decimal, precision: 14, scale: 2, null: false
      add :cgst, :decimal, precision: 14, scale: 2, null: false, default: 0
      add :sgst, :decimal, precision: 14, scale: 2, null: false, default: 0
      add :igst, :decimal, precision: 14, scale: 2, null: false, default: 0
      add :round_off, :decimal, precision: 12, scale: 2, null: false, default: 0
      add :grand_total, :decimal, precision: 14, scale: 2, null: false
      add :status, :string, null: false, default: "open"
      add :cancelled_at, :utc_datetime
      add :cancel_reason, :string
      add :created_by, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:purchase_bills, [:reference])
    # The same vendor bill number may not be entered twice in a financial year.
    create unique_index(:purchase_bills, [:vendor_id, :bill_key, :fy_start],
             name: :purchase_bills_vendor_bill_no_index
           )

    create index(:purchase_bills, [:bill_date])

    create table(:purchase_bill_lines) do
      add :purchase_bill_id, references(:purchase_bills, on_delete: :delete_all), null: false
      add :category_id, references(:expense_categories, on_delete: :restrict), null: false
      add :item_id, references(:items, on_delete: :nilify_all)
      add :description, :string, null: false
      add :hsn_sac, :string, size: 8
      add :qty, :decimal, precision: 14, scale: 3, null: false
      add :rate, :decimal, precision: 14, scale: 2, null: false
      add :tax_rate, :decimal, precision: 5, scale: 2, null: false
      add :line_total, :decimal, precision: 14, scale: 2, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:purchase_bill_lines, [:purchase_bill_id])
    create index(:purchase_bill_lines, [:category_id])

    create table(:attachments) do
      add :purchase_bill_id, references(:purchase_bills, on_delete: :delete_all), null: false
      add :filename, :string, null: false
      add :content_type, :string, null: false
      add :byte_size, :integer, null: false
      add :sha256, :string, null: false
      add :storage_key, :string, null: false
      add :uploaded_by, :string

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:attachments, [:storage_key])
    create index(:attachments, [:purchase_bill_id])

    create table(:receipts) do
      add :number, :string, null: false
      add :date, :date, null: false
      add :customer_id, references(:customers, on_delete: :restrict), null: false
      add :mode, :string, null: false
      add :reference, :string
      add :amount, :decimal, precision: 14, scale: 2, null: false
      add :tds_amount, :decimal, precision: 14, scale: 2, null: false, default: 0
      add :notes, :text
      add :status, :string, null: false, default: "active"
      add :cancelled_at, :utc_datetime
      add :cancel_reason, :string
      add :created_by, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:receipts, [:number])
    create index(:receipts, [:customer_id])
    create index(:receipts, [:date])

    create table(:receipt_allocations) do
      add :receipt_id, references(:receipts, on_delete: :delete_all), null: false
      add :invoice_id, references(:invoices, on_delete: :restrict), null: false
      add :amount, :decimal, precision: 14, scale: 2, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:receipt_allocations, [:invoice_id])
    create unique_index(:receipt_allocations, [:receipt_id, :invoice_id])

    create table(:vendor_payments) do
      add :number, :string, null: false
      add :date, :date, null: false
      add :vendor_id, references(:vendors, on_delete: :restrict), null: false
      add :mode, :string, null: false
      add :reference, :string
      add :amount, :decimal, precision: 14, scale: 2, null: false
      add :tds_amount, :decimal, precision: 14, scale: 2, null: false, default: 0
      add :notes, :text
      add :status, :string, null: false, default: "active"
      add :cancelled_at, :utc_datetime
      add :cancel_reason, :string
      add :created_by, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:vendor_payments, [:number])
    create index(:vendor_payments, [:vendor_id])
    create index(:vendor_payments, [:date])

    create table(:payment_allocations) do
      add :vendor_payment_id, references(:vendor_payments, on_delete: :delete_all), null: false
      add :purchase_bill_id, references(:purchase_bills, on_delete: :restrict), null: false
      add :amount, :decimal, precision: 14, scale: 2, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:payment_allocations, [:purchase_bill_id])
    create unique_index(:payment_allocations, [:vendor_payment_id, :purchase_bill_id])
  end
end
