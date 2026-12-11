defmodule RealinvoiceCloud.Gst.States do
  @moduledoc """
  India's states and union territories, keyed by their GST state code.

  The first two digits of every GSTIN are one of these codes, which is how a
  customer's state can be read straight off their registration number.

  Place of supply is chosen from this list rather than typed, because the
  intra-/inter-state decision in `RealinvoiceCloud.Gst.Tax` compares names:
  "TamilNadu" or "Tamil  Nadu" typed by hand would silently charge IGST where
  CGST + SGST was due. A picker cannot be misspelt.
  """

  # Codes as issued by GSTN. 25 (Daman and Diu) and 28 (undivided Andhra
  # Pradesh) are legacy codes still found on older registrations; they map to the
  # territories that carry them today.
  @states [
    {"01", "Jammu and Kashmir"},
    {"02", "Himachal Pradesh"},
    {"03", "Punjab"},
    {"04", "Chandigarh"},
    {"05", "Uttarakhand"},
    {"06", "Haryana"},
    {"07", "Delhi"},
    {"08", "Rajasthan"},
    {"09", "Uttar Pradesh"},
    {"10", "Bihar"},
    {"11", "Sikkim"},
    {"12", "Arunachal Pradesh"},
    {"13", "Nagaland"},
    {"14", "Manipur"},
    {"15", "Mizoram"},
    {"16", "Tripura"},
    {"17", "Meghalaya"},
    {"18", "Assam"},
    {"19", "West Bengal"},
    {"20", "Jharkhand"},
    {"21", "Odisha"},
    {"22", "Chhattisgarh"},
    {"23", "Madhya Pradesh"},
    {"24", "Gujarat"},
    {"26", "Dadra and Nagar Haveli and Daman and Diu"},
    {"27", "Maharashtra"},
    {"29", "Karnataka"},
    {"30", "Goa"},
    {"31", "Lakshadweep"},
    {"32", "Kerala"},
    {"33", "Tamil Nadu"},
    {"34", "Puducherry"},
    {"35", "Andaman and Nicobar Islands"},
    {"36", "Telangana"},
    {"37", "Andhra Pradesh"},
    {"38", "Ladakh"},
    {"97", "Other Territory"}
  ]

  @legacy %{"25" => "26", "28" => "37"}

  @by_code Map.new(@states)

  @doc """
  Every state and territory, ordered by name, as `{name, code}` — the shape a
  `<select>` wants.
  """
  def options do
    @states
    |> Enum.map(fn {code, name} -> {name, code} end)
    |> Enum.sort_by(fn {name, _code} -> name end)
  end

  @doc """
  Every canonical name, ordered by name.
  """
  def names, do: Enum.map(options(), &elem(&1, 0))

  @doc """
  The name for a GST state code, or `nil`.

      iex> RealinvoiceCloud.Gst.States.name("33")
      "Tamil Nadu"
  """
  def name(code) when is_binary(code) do
    Map.get(@by_code, Map.get(@legacy, code, code))
  end

  def name(_code), do: nil

  @doc """
  The state a GSTIN is registered in, or `nil` when it does not start with a
  known state code.

      iex> RealinvoiceCloud.Gst.States.from_gstin("29AACCN5678K1ZS")
      "Karnataka"
  """
  def from_gstin(gstin) when is_binary(gstin) do
    case String.trim(gstin) do
      <<code::binary-size(2), _rest::binary>> -> name(code)
      _too_short -> nil
    end
  end

  def from_gstin(_gstin), do: nil

  @doc """
  The PAN embedded in a GSTIN (characters 3–12), or `nil` if it is too short.
  """
  def pan_from_gstin(gstin) when is_binary(gstin) do
    case String.trim(gstin) |> String.upcase() do
      <<_code::binary-size(2), pan::binary-size(10), _rest::binary>> -> pan
      _too_short -> nil
    end
  end

  def pan_from_gstin(_gstin), do: nil

  # The two-letter abbreviations the desktop app stores as a customer's place of
  # supply ("TN", "KA"). Where two are in common use (OD/OR, TS/TG, UK/UT, CG/CT)
  # both are read; the first one listed for a state is the one written.
  @abbreviations [
    {"JK", "01"},
    {"HP", "02"},
    {"PB", "03"},
    {"CH", "04"},
    {"UK", "05"},
    {"UT", "05"},
    {"HR", "06"},
    {"DL", "07"},
    {"RJ", "08"},
    {"UP", "09"},
    {"BR", "10"},
    {"SK", "11"},
    {"AR", "12"},
    {"NL", "13"},
    {"MN", "14"},
    {"MZ", "15"},
    {"TR", "16"},
    {"ML", "17"},
    {"AS", "18"},
    {"WB", "19"},
    {"JH", "20"},
    {"OD", "21"},
    {"OR", "21"},
    {"CG", "22"},
    {"CT", "22"},
    {"MP", "23"},
    {"GJ", "24"},
    {"DN", "26"},
    {"DD", "26"},
    {"MH", "27"},
    {"KA", "29"},
    {"GA", "30"},
    {"LD", "31"},
    {"KL", "32"},
    {"TN", "33"},
    {"PY", "34"},
    {"AN", "35"},
    {"TS", "36"},
    {"TG", "36"},
    {"AP", "37"},
    {"LA", "38"},
    {"OT", "97"}
  ]

  @code_by_abbreviation Map.new(@abbreviations)
  @abbreviation_by_name @abbreviations
                        |> Enum.reverse()
                        |> Map.new(fn {abbr, code} -> {Map.fetch!(@by_code, code), abbr} end)

  @doc """
  The canonical name for whatever a desk sent as a place of supply: a two-letter
  abbreviation ("TN"), a GST state code ("33") or a name. `nil` when it is none
  of those.

      iex> RealinvoiceCloud.Gst.States.from_desk(" tn ")
      "Tamil Nadu"
  """
  def from_desk(value) when is_binary(value) do
    trimmed = String.trim(value)
    upper = String.upcase(trimmed)

    cond do
      Map.has_key?(@code_by_abbreviation, upper) -> name(@code_by_abbreviation[upper])
      name(trimmed) -> name(trimmed)
      true -> Enum.find(names(), &(String.downcase(&1) == String.downcase(trimmed)))
    end
  end

  def from_desk(_value), do: nil

  @doc """
  The two-letter abbreviation the desktop app uses for a canonical name, or
  `nil`.

      iex> RealinvoiceCloud.Gst.States.abbreviation("Karnataka")
      "KA"
  """
  @abbreviations_set @abbreviation_by_name |> Map.values() |> MapSet.new()

  def abbreviation(name) when is_binary(name) do
    case Map.get(@abbreviation_by_name, name) do
      nil ->
        # Already a two-letter code, so there is nothing to abbreviate. Worth handling
        # rather than returning nil: the column is only validated for length, so a code
        # can be stored in it, and a nil here reaches a desk as a null place of supply —
        # which its own schema refuses, losing the record. Found by pointing a real desk
        # at a real back office.
        if MapSet.member?(@abbreviations_set, name), do: name, else: nil

      abbreviation ->
        abbreviation
    end
  end

  def abbreviation(_name), do: nil

  @doc """
  Whether a name is one of the canonical names above.
  """
  def known?(name) when is_binary(name), do: name in names()
  def known?(_name), do: false
end
