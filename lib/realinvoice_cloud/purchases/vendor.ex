defmodule RealinvoiceCloud.Purchases.Vendor do
  @moduledoc """
  A supplier the business buys from. Its state decides whether a purchase bill
  carries CGST + SGST (same state) or IGST.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias RealinvoiceCloud.Gst.Gstin
  alias RealinvoiceCloud.Gst.States

  schema "vendors" do
    field :name, :string
    field :gstin, :string
    field :pan, :string
    field :state, :string
    field :address, :string
    field :phone, :string
    field :email, :string
    field :payment_terms_days, :integer, default: 30
    field :active, :boolean, default: true
    field :created_by, :string

    has_many :bills, RealinvoiceCloud.Purchases.PurchaseBill

    timestamps(type: :utc_datetime)
  end

  def changeset(vendor, attrs) do
    vendor
    |> cast(attrs, [
      :name,
      :gstin,
      :pan,
      :state,
      :address,
      :phone,
      :email,
      :payment_terms_days,
      :active
    ])
    |> update_change(:gstin, &normalise/1)
    |> update_change(:pan, &normalise/1)
    |> fill_from_gstin()
    |> validate_required([:name, :state])
    |> validate_length(:name, max: 160)
    |> validate_length(:address, max: 500)
    |> validate_length(:phone, max: 20)
    |> validate_inclusion(:state, States.names(), message: "is not a state or union territory")
    |> validate_format(:pan, ~r/^[A-Z]{5}[0-9]{4}[A-Z]$/, message: "is not a valid PAN")
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/, message: "is not an email address")
    |> validate_number(:payment_terms_days,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 365
    )
    |> validate_gstin()
    |> unique_constraint(:gstin, message: "is already on another vendor")
  end

  defp fill_from_gstin(changeset) do
    gstin = get_field(changeset, :gstin)

    if gstin && Gstin.valid?(gstin) do
      changeset
      |> then(
        &if(get_field(&1, :state), do: &1, else: put_change(&1, :state, States.from_gstin(gstin)))
      )
      |> then(&if(get_field(&1, :pan), do: &1, else: put_change(&1, :pan, Gstin.pan(gstin))))
    else
      changeset
    end
  end

  defp validate_gstin(changeset) do
    case get_field(changeset, :gstin) do
      nil ->
        changeset

      gstin ->
        cond do
          not Gstin.valid?(gstin) ->
            add_error(changeset, :gstin, "is not a valid GSTIN (check digit does not match)")

          States.from_gstin(gstin) != get_field(changeset, :state) ->
            add_error(changeset, :state, "does not match the GSTIN's state code")

          true ->
            changeset
        end
    end
  end

  defp normalise(nil), do: nil

  defp normalise(value) do
    case value |> String.trim() |> String.upcase() do
      "" -> nil
      v -> v
    end
  end
end
