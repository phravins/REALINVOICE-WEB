defmodule RealinvoiceCloud.Gst.StatesTest do
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Gst.States

  doctest States

  test "names a state from its GST code" do
    assert States.name("33") == "Tamil Nadu"
    assert States.name("29") == "Karnataka"
    assert States.name("07") == "Delhi"
    assert States.name("38") == "Ladakh"
    assert States.name("00") == nil
    assert States.name(nil) == nil
  end

  test "legacy codes land on the territory that carries them today" do
    assert States.name("25") == "Dadra and Nagar Haveli and Daman and Diu"
    assert States.name("28") == "Andhra Pradesh"
  end

  test "reads the state off a GSTIN" do
    assert States.from_gstin("33AABCV1234M1ZG") == "Tamil Nadu"
    assert States.from_gstin(" 29AACCN5678K1ZS ") == "Karnataka"
    assert States.from_gstin("99ZZZZZ0000Z1Z0") == nil
    assert States.from_gstin("3") == nil
    assert States.from_gstin(nil) == nil
  end

  test "reads the PAN off a GSTIN" do
    assert States.pan_from_gstin("33aabcv1234m1zg") == "AABCV1234M"
    assert States.pan_from_gstin("33AABC") == nil
  end

  test "lists every option once, by name, with the home state among them" do
    names = States.names()

    assert names == Enum.sort(names)
    assert names == Enum.uniq(names)
    assert "Tamil Nadu" in names
    assert length(names) == 37
  end

  test "knows its own names and nothing else" do
    assert States.known?("Kerala")
    refute States.known?("TamilNadu")
    refute States.known?(nil)
  end
end
