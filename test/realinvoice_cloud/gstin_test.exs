defmodule RealinvoiceCloud.Billing.GstinTest do
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Billing.Gstin

  describe "valid?/1" do
    test "accepts GSTINs whose check character is right" do
      # Published examples with genuine check characters.
      assert Gstin.valid?("27AAPFU0939F1ZV")
      assert Gstin.valid?("29AAGCB7383J1Z4")
    end

    test "is forgiving about case and surrounding space" do
      assert Gstin.valid?(" 27aapfu0939f1zv ")
    end

    test "catches a single mistyped character" do
      refute Gstin.valid?("27AAPFU0939F1ZW")
      # Two digits transposed in the PAN.
      refute Gstin.valid?("27AAPFU0993F1ZV")
    end

    test "rejects anything not shaped like a GSTIN" do
      refute Gstin.valid?("NOPE")
      refute Gstin.valid?("27AAPFU0939F1YV")
      refute Gstin.valid?(nil)
    end
  end

  test "check_character/1 computes the mod-36 digit" do
    assert Gstin.check_character("27AAPFU0939F1Z") == "V"
    assert Gstin.check_character("33AABCV1234M1Z") == "G"
  end

  test "state/1 reads the registration state from the code" do
    assert Gstin.state("29AAGCB7383J1Z4") == {"29", "Karnataka"}
    assert Gstin.state("33AABCV1234M1ZG") == {"33", "Tamil Nadu"}
    assert Gstin.state("99AAGCB7383J1Z4") == nil
    assert Gstin.state(nil) == nil
  end

  test "pan/1 is characters 3 to 12" do
    assert Gstin.pan("27AAPFU0939F1ZV") == "AAPFU0939F"
  end
end
