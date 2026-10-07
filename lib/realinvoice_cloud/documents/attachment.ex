defmodule RealinvoiceCloud.Documents.Attachment do
  @moduledoc """
  A file attached to a purchase bill (the vendor's scanned or PDF bill).
  The bytes live outside the web root under a random `storage_key`; this row
  is the only way to find them, and only an authorised download serves them.
  """
  use Ecto.Schema

  schema "attachments" do
    belongs_to :purchase_bill, RealinvoiceCloud.Purchases.PurchaseBill
    field :filename, :string
    field :content_type, :string
    field :byte_size, :integer
    field :sha256, :string
    field :storage_key, :string
    field :uploaded_by, :string

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
