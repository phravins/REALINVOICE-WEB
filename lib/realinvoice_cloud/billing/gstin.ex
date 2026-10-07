defmodule RealinvoiceCloud.Billing.Gstin do
  @moduledoc """
  GSTIN checks beyond its shape.

  A GSTIN is 15 characters: a 2-digit state code, the holder's PAN, an entity
  number, a literal `Z`, and a check character. The check character is a
  mod-36 checksum over the first fourteen (the algorithm GSTN publishes), so a
  single mistyped character — the commonest way a GSTIN goes wrong — is caught
  before it reaches an invoice and the recipient's input tax credit.
  """

  alias RealinvoiceCloud.Billing.IndianStates

  @format ~r/^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/
  @alphabet ~c"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"

  @doc """
  Whether a GSTIN is well formed and its check character is right.
  """
  def valid?(gstin) when is_binary(gstin) do
    gstin = normalise(gstin)
    Regex.match?(@format, gstin) and String.last(gstin) == check_character(gstin)
  end

  def valid?(_gstin), do: false

  @doc """
  The check character a GSTIN's first fourteen characters call for.
  """
  def check_character(gstin) when byte_size(gstin) >= 14 do
    sum =
      gstin
      |> binary_part(0, 14)
      |> String.to_charlist()
      |> Enum.with_index()
      |> Enum.reduce(0, fn {char, index}, acc ->
        product = value(char) * if(rem(index, 2) == 0, do: 1, else: 2)
        acc + div(product, 36) + rem(product, 36)
      end)

    <<Enum.at(@alphabet, rem(36 - rem(sum, 36), 36))>>
  end

  @doc """
  The state a GSTIN is registered in, as `{code, name}`, or `nil`.
  """
  def state(gstin) when is_binary(gstin) do
    code = gstin |> normalise() |> String.slice(0, 2)

    case IndianStates.name(code) do
      nil -> nil
      name -> {code, name}
    end
  end

  def state(_gstin), do: nil

  @doc """
  The PAN embedded in a GSTIN.
  """
  def pan(gstin), do: IndianStates.pan_from_gstin(gstin)

  defp normalise(gstin), do: gstin |> String.trim() |> String.upcase()

  defp value(char), do: Enum.find_index(@alphabet, &(&1 == char)) || 0
end
