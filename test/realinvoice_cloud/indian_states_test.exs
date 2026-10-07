defmodule RealinvoiceCloud.Billing.IndianStatesTest do
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Billing.IndianStates

  doctest IndianStates

  test "names a state from its GST code" do
    assert IndianStates.name("33") == "Tamil Nadu"
    assert IndianStates.name("29") == "Karnataka"
    assert IndianStates.name("07") == "Delhi"
    assert IndianStates.name("38") == "Ladakh"
    assert IndianStates.name("00") == nil
    assert IndianStates.name(nil) == nil
  end

  test "legacy codes land on the territory that carries them today" do
    assert IndianStates.name("25") == "Dadra and Nagar Haveli and Daman and Diu"
    assert IndianStates.name("28") == "Andhra Pradesh"
  end

  test "reads the state off a GSTIN" do
    assert IndianStates.from_gstin("33AABCV1234M1ZG") == "Tamil Nadu"
    assert IndianStates.from_gstin(" 29AACCN5678K1ZS ") == "Karnataka"
    assert IndianStates.from_gstin("99ZZZZZ0000Z1Z0") == nil
    assert IndianStates.from_gstin("3") == nil
    assert IndianStates.from_gstin(nil) == nil
  end

  test "reads the PAN off a GSTIN" do
    assert IndianStates.pan_from_gstin("33aabcv1234m1zg") == "AABCV1234M"
    assert IndianStates.pan_from_gstin("33AABC") == nil
  end

  test "lists every option once, by name, with the home state among them" do
    names = IndianStates.names()

    assert names == Enum.sort(names)
    assert names == Enum.uniq(names)
    assert "Tamil Nadu" in names
    assert length(names) == 37
  end

  test "knows its own names and nothing else" do
    assert IndianStates.known?("Kerala")
    refute IndianStates.known?("TamilNadu")
    refute IndianStates.known?(nil)
  end
end
