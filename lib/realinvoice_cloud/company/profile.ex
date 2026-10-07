defmodule RealinvoiceCloud.Company.Profile do
  @moduledoc """
  The business itself: the supplier printed on every invoice and the state its
  GST is registered in. One row.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias RealinvoiceCloud.Gst.Gstin
  alias RealinvoiceCloud.Gst.States

  @pan_format ~r/^[A-Z]{5}[0-9]{4}[A-Z]$/
  @ifsc_format ~r/^[A-Z]{4}0[A-Z0-9]{6}$/

  schema "company_profiles" do
    field :legal_name, :string
    field :trade_name, :string
    field :address, :string
    field :state, :string
    field :gstin, :string
    field :pan, :string
    field :phone, :string
    field :email, :string
    field :bank_name, :string
    field :bank_account, :string
    field :ifsc, :string
    field :upi_id, :string
    field :invoice_terms, :string
    field :books_locked_until, :date

    timestamps(type: :utc_datetime)
  end

  @fields ~w(legal_name trade_name address state gstin pan phone email bank_name bank_account
             ifsc upi_id invoice_terms)a

  @doc """
  Validates the profile. The GSTIN must pass its check digit and agree with the
  chosen state and PAN, because all three are printed on the invoice.
  """
  def changeset(profile, attrs) do
    profile
    |> cast(attrs, @fields)
    |> update_change(:gstin, &upcase/1)
    |> update_change(:pan, &upcase/1)
    |> update_change(:ifsc, &upcase/1)
    |> fill_from_gstin()
    |> validate_required([:legal_name, :state])
    |> validate_length(:legal_name, max: 160)
    |> validate_length(:trade_name, max: 160)
    |> validate_length(:address, max: 500)
    |> validate_length(:invoice_terms, max: 2000)
    |> validate_inclusion(:state, States.names(), message: "is not a state or union territory")
    |> validate_format(:pan, @pan_format, message: "is not a valid PAN")
    |> validate_format(:ifsc, @ifsc_format, message: "is not a valid IFSC")
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/, message: "is not an email address")
    |> validate_gstin()
  end

  defp fill_from_gstin(changeset) do
    gstin = get_field(changeset, :gstin)

    changeset
    |> then(fn cs ->
      if is_nil(get_field(cs, :state)) && States.from_gstin(gstin),
        do: put_change(cs, :state, States.from_gstin(gstin)),
        else: cs
    end)
    |> then(fn cs ->
      if is_nil(get_field(cs, :pan)) && Gstin.valid?(gstin || ""),
        do: put_change(cs, :pan, Gstin.pan(gstin)),
        else: cs
    end)
  end

  defp validate_gstin(changeset) do
    gstin = get_field(changeset, :gstin)

    cond do
      gstin in [nil, ""] ->
        changeset

      not Gstin.valid?(gstin) ->
        add_error(changeset, :gstin, "is not a valid GSTIN (check digit does not match)")

      States.from_gstin(gstin) != get_field(changeset, :state) ->
        add_error(changeset, :state, "does not match the GSTIN's state code")

      get_field(changeset, :pan) not in [nil, Gstin.pan(gstin)] ->
        add_error(changeset, :pan, "does not match the PAN inside the GSTIN")

      true ->
        changeset
    end
  end

  defp upcase(nil), do: nil

  defp upcase(value) do
    case value |> String.trim() |> String.upcase() do
      "" -> nil
      v -> v
    end
  end
end
