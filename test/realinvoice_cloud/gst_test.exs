defmodule RealinvoiceCloud.Billing.GstTest do
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Billing.Gst

  defp line(qty, rate, tax_rate), do: %{qty: qty, rate: rate, tax_rate: tax_rate}

  describe "price_line/1" do
    test "a line's taxable value is quantity times rate" do
      priced = Gst.price_line(line("3", "1500.00", "18"))

      assert Decimal.equal?(priced.line_total, Decimal.new("4500.00"))
      assert Decimal.equal?(priced.tax, Decimal.new("810.00"))
    end

    test "rounds to the paisa" do
      priced = Gst.price_line(line("3", "33.333", "18"))

      assert Decimal.equal?(priced.line_total, Decimal.new("100.00"))
      assert Decimal.equal?(priced.tax, Decimal.new("18.00"))
    end

    test "a zero-rated line carries no tax" do
      priced = Gst.price_line(line("2", "500.00", "0"))

      assert Decimal.equal?(priced.line_total, Decimal.new("1000.00"))
      assert Decimal.equal?(priced.tax, Decimal.new("0"))
    end

    test "reads string, decimal and integer inputs alike" do
      from_strings = Gst.price_line(%{qty: "2", rate: "10.50", tax_rate: "5"})

      from_decimals =
        Gst.price_line(%{qty: Decimal.new(2), rate: Decimal.new("10.50"), tax_rate: 5})

      assert Decimal.equal?(from_strings.line_total, from_decimals.line_total)
      assert Decimal.equal?(from_strings.tax, from_decimals.tax)
    end

    test "a blank field counts as nothing rather than crashing" do
      priced = Gst.price_line(%{qty: "", rate: "", tax_rate: ""})

      assert Decimal.equal?(priced.line_total, Decimal.new(0))
    end
  end

  describe "totals/2" do
    test "an intra-state sale splits the tax into CGST and SGST" do
      totals = Gst.totals([line("1", "1000.00", "18")], "Tamil Nadu")

      assert Decimal.equal?(totals.subtotal, Decimal.new("1000.00"))
      assert Decimal.equal?(totals.cgst, Decimal.new("90.00"))
      assert Decimal.equal?(totals.sgst, Decimal.new("90.00"))
      assert Decimal.equal?(totals.igst, Decimal.new("0.00"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("1180.00"))
    end

    test "an inter-state sale is all IGST" do
      totals = Gst.totals([line("1", "1000.00", "18")], "Karnataka")

      assert Decimal.equal?(totals.igst, Decimal.new("180.00"))
      assert Decimal.equal?(totals.cgst, Decimal.new("0.00"))
      assert Decimal.equal?(totals.sgst, Decimal.new("0.00"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("1180.00"))
    end

    test "a counter sale is billed where it stands" do
      totals = Gst.totals([line("1", "1000.00", "18")], nil)

      assert Decimal.equal?(totals.cgst, Decimal.new("90.00"))
      assert Decimal.equal?(totals.igst, Decimal.new("0.00"))
    end

    test "an odd number of paisa still splits back to the exact tax" do
      # 18% of 100.05 is 18.009, which rounds to 18.01 — an odd number of paisa.
      totals = Gst.totals([line("1", "100.05", "18")], "Tamil Nadu")

      assert Decimal.equal?(totals.tax_total, Decimal.new("18.01"))
      assert Decimal.equal?(totals.cgst, Decimal.new("9.01"))
      assert Decimal.equal?(totals.sgst, Decimal.new("9.00"))
      # The invariant that matters: neither half is invented, and together they
      # are the tax charged.
      assert Decimal.equal?(Decimal.add(totals.cgst, totals.sgst), totals.tax_total)
      assert Decimal.equal?(totals.grand_total, Decimal.new("118.06"))
    end

    test "several lines at different tax rates each round on their own" do
      totals =
        Gst.totals(
          [line("1", "100.00", "18"), line("2", "50.00", "5"), line("1", "999.99", "12")],
          "Tamil Nadu"
        )

      assert Decimal.equal?(totals.subtotal, Decimal.new("1199.99"))
      # 18.00 + 5.00 + 120.00
      assert Decimal.equal?(totals.tax_total, Decimal.new("143.00"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("1342.99"))
    end

    test "no lines totals to zero rather than blowing up" do
      totals = Gst.totals([], "Tamil Nadu")

      assert Decimal.equal?(totals.grand_total, Decimal.new("0.00"))
      assert totals.lines == []
    end

    test "returns the priced lines so a caller stores exactly what it showed" do
      totals = Gst.totals([line("2", "250.00", "18")], nil)

      assert [priced] = totals.lines
      assert Decimal.equal?(priced.line_total, Decimal.new("500.00"))
    end
  end

  describe "intra_state?/1" do
    test "the home state, in any casing or with stray spacing" do
      assert Gst.intra_state?("Tamil Nadu")
      assert Gst.intra_state?("  tamil nadu ")
      assert Gst.intra_state?("TAMIL NADU")
    end

    test "anywhere else is inter-state" do
      refute Gst.intra_state?("Karnataka")
      refute Gst.intra_state?("Kerala")
    end

    test "no recorded place of supply is treated as local" do
      assert Gst.intra_state?(nil)
      assert Gst.intra_state?("")
    end
  end
end
