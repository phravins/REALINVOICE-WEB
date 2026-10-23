defmodule RealinvoiceCloud.Gst.TaxTest do
  use RealinvoiceCloud.DataCase, async: true

  alias RealinvoiceCloud.Gst.Tax

  defp line(qty, rate, tax_rate), do: %{qty: qty, rate: rate, tax_rate: tax_rate}

  describe "price_line/1" do
    test "a line's taxable value is quantity times rate" do
      priced = Tax.price_line(line("3", "1500.00", "18"))

      assert Decimal.equal?(priced.line_total, Decimal.new("4500.00"))
      assert Decimal.equal?(priced.tax, Decimal.new("810.00"))
    end

    test "rounds to the paisa" do
      priced = Tax.price_line(line("3", "33.333", "18"))

      assert Decimal.equal?(priced.line_total, Decimal.new("100.00"))
      assert Decimal.equal?(priced.tax, Decimal.new("18.00"))
    end

    test "a zero-rated line carries no tax" do
      priced = Tax.price_line(line("2", "500.00", "0"))

      assert Decimal.equal?(priced.line_total, Decimal.new("1000.00"))
      assert Decimal.equal?(priced.tax, Decimal.new("0"))
    end

    test "reads string, decimal and integer inputs alike" do
      from_strings = Tax.price_line(%{qty: "2", rate: "10.50", tax_rate: "5"})

      from_decimals =
        Tax.price_line(%{qty: Decimal.new(2), rate: Decimal.new("10.50"), tax_rate: 5})

      assert Decimal.equal?(from_strings.line_total, from_decimals.line_total)
      assert Decimal.equal?(from_strings.tax, from_decimals.tax)
    end

    test "a blank field counts as nothing rather than crashing" do
      priced = Tax.price_line(%{qty: "", rate: "", tax_rate: ""})

      assert Decimal.equal?(priced.line_total, Decimal.new(0))
    end
  end

  describe "totals/2" do
    test "an intra-state sale splits the tax into CGST and SGST" do
      totals = Tax.totals([line("1", "1000.00", "18")], "Tamil Nadu")

      assert Decimal.equal?(totals.subtotal, Decimal.new("1000.00"))
      assert Decimal.equal?(totals.cgst, Decimal.new("90.00"))
      assert Decimal.equal?(totals.sgst, Decimal.new("90.00"))
      assert Decimal.equal?(totals.igst, Decimal.new("0.00"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("1180.00"))
    end

    test "an inter-state sale is all IGST" do
      totals = Tax.totals([line("1", "1000.00", "18")], "Karnataka")

      assert Decimal.equal?(totals.igst, Decimal.new("180.00"))
      assert Decimal.equal?(totals.cgst, Decimal.new("0.00"))
      assert Decimal.equal?(totals.sgst, Decimal.new("0.00"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("1180.00"))
    end

    test "a counter sale is billed where it stands" do
      totals = Tax.totals([line("1", "1000.00", "18")], nil)

      assert Decimal.equal?(totals.cgst, Decimal.new("90.00"))
      assert Decimal.equal?(totals.igst, Decimal.new("0.00"))
    end

    test "an odd number of paisa still splits back to the exact tax" do
      # 18% of 100.05 is 18.009, which rounds to 18.01 — an odd number of paisa.
      totals = Tax.totals([line("1", "100.05", "18")], "Tamil Nadu")

      assert Decimal.equal?(totals.tax_total, Decimal.new("18.01"))
      assert Decimal.equal?(totals.cgst, Decimal.new("9.01"))
      assert Decimal.equal?(totals.sgst, Decimal.new("9.00"))
      # The invariant that matters: neither half is invented, and together they
      # are the tax charged.
      assert Decimal.equal?(Decimal.add(totals.cgst, totals.sgst), totals.tax_total)
      # 118.06 exactly; payable rounds to the rupee and says by how much.
      assert Decimal.equal?(Decimal.add(totals.subtotal, totals.tax_total), Decimal.new("118.06"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("118.00"))
      assert Decimal.equal?(totals.round_off, Decimal.new("-0.06"))
    end

    test "several lines at different tax rates each round on their own" do
      totals =
        Tax.totals(
          [line("1", "100.00", "18"), line("2", "50.00", "5"), line("1", "999.99", "12")],
          "Tamil Nadu"
        )

      assert Decimal.equal?(totals.subtotal, Decimal.new("1199.99"))
      # 18.00 + 5.00 + 120.00
      assert Decimal.equal?(totals.tax_total, Decimal.new("143.00"))
      # 1342.99 rounds up to the rupee.
      assert Decimal.equal?(totals.grand_total, Decimal.new("1343.00"))
      assert Decimal.equal?(totals.round_off, Decimal.new("0.01"))
    end

    test "rounds the payable half up and never touches the tax" do
      # 150.42 taxable + 27.08 tax = 177.50 exactly: half a rupee rounds up.
      totals = Tax.totals([line("1", "150.4237", "18")], "Tamil Nadu")

      assert Decimal.equal?(totals.subtotal, Decimal.new("150.42"))
      assert Decimal.equal?(totals.tax_total, Decimal.new("27.08"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("178.00"))
      assert Decimal.equal?(totals.round_off, Decimal.new("0.50"))
    end

    test "rounding can be switched off" do
      Application.put_env(:realinvoice_cloud, :round_off_to_rupee, false)
      on_exit(fn -> Application.delete_env(:realinvoice_cloud, :round_off_to_rupee) end)

      totals = Tax.totals([line("1", "100.05", "18")], "Tamil Nadu")

      assert Decimal.equal?(totals.grand_total, Decimal.new("118.06"))
      assert Decimal.equal?(totals.round_off, Decimal.new("0.00"))
    end
  end

  describe "hsn_summary/2" do
    test "groups stored lines by HSN and rate, split CGST/SGST at home" do
      lines = [
        %{hsn_sac: "8517", tax_rate: Decimal.new("18"), line_total: Decimal.new("1000.00")},
        %{hsn_sac: "8517", tax_rate: Decimal.new("18"), line_total: Decimal.new("500.00")},
        %{hsn_sac: "9983", tax_rate: Decimal.new("12"), line_total: Decimal.new("100.05")}
      ]

      summary = Tax.hsn_summary(lines, "Tamil Nadu")

      assert [goods, service] = summary.rows
      assert goods.hsn_sac == "8517"
      assert Decimal.equal?(goods.taxable, Decimal.new("1500.00"))
      assert Decimal.equal?(goods.tax, Decimal.new("270.00"))
      assert Decimal.equal?(goods.cgst, Decimal.new("135.00"))
      assert Decimal.equal?(goods.sgst, Decimal.new("135.00"))
      assert Decimal.equal?(service.tax, Decimal.new("12.01"))
      assert Decimal.equal?(Decimal.add(service.cgst, service.sgst), service.tax)
      assert Decimal.equal?(summary.tax_total, Decimal.new("282.01"))
    end

    test "is all IGST for an inter-state supply, and falls back to the item's code" do
      lines = [
        %{
          hsn_sac: nil,
          item: %{hsn_sac: "8471"},
          tax_rate: Decimal.new("18"),
          line_total: Decimal.new("100")
        }
      ]

      assert %{rows: [row], intra_state?: false} = Tax.hsn_summary(lines, "Karnataka")
      assert row.hsn_sac == "8471"
      assert Decimal.equal?(row.igst, Decimal.new("18.00"))
      assert Decimal.equal?(row.cgst, 0)
    end

    test "no lines totals to zero rather than blowing up" do
      totals = Tax.totals([], "Tamil Nadu")

      assert Decimal.equal?(totals.grand_total, Decimal.new("0.00"))
      assert totals.lines == []
    end

    test "returns the priced lines so a caller stores exactly what it showed" do
      totals = Tax.totals([line("2", "250.00", "18")], nil)

      assert [priced] = totals.lines
      assert Decimal.equal?(priced.line_total, Decimal.new("500.00"))
    end
  end

  describe "discounts" do
    test "come off the taxable value before tax" do
      priced = Tax.price_line(%{qty: "2", rate: "1000.00", tax_rate: "18", discount: "10"})

      # 2000 less 10% is 1800; tax is 18% of 1800, not of 2000.
      assert Decimal.equal?(priced.line_total, Decimal.new("1800.00"))
      assert Decimal.equal?(priced.tax, Decimal.new("324.00"))
      assert Decimal.equal?(priced.discount_amount, Decimal.new("200.00"))
    end

    test "a fractional discount on a fractional quantity rounds once" do
      # 3.5 x 99.99 = 349.965; 12.5% off = 43.745625; net 306.219375 -> 306.22
      priced = Tax.price_line(%{qty: "3.5", rate: "99.99", tax_rate: "5", discount: "12.5"})

      assert Decimal.equal?(priced.line_total, Decimal.new("306.22"))
      assert Decimal.equal?(priced.tax, Decimal.new("15.31"))
      # What was given away and what was charged add back to the rounded gross.
      assert Decimal.equal?(
               Decimal.add(priced.line_total, priced.discount_amount),
               Decimal.new("349.97")
             )
    end

    test "a 100% discount makes a free line, with no tax" do
      priced = Tax.price_line(%{qty: "1", rate: "500.00", tax_rate: "18", discount: "100"})

      assert Decimal.equal?(priced.line_total, Decimal.new("0"))
      assert Decimal.equal?(priced.tax, Decimal.new("0"))
      assert Decimal.equal?(priced.discount_amount, Decimal.new("500.00"))
    end

    test "no discount and a zero discount price the same" do
      without = Tax.price_line(%{qty: "3", rate: "1500.00", tax_rate: "18"})
      zero = Tax.price_line(%{qty: "3", rate: "1500.00", tax_rate: "18", discount: "0"})

      assert Decimal.equal?(without.line_total, zero.line_total)
      assert Decimal.equal?(without.tax, zero.tax)
      assert Decimal.equal?(without.discount_amount, Decimal.new("0"))
    end

    test "string-keyed lines from a form price like atom-keyed ones" do
      atoms = Tax.price_line(%{qty: "2", rate: "250", tax_rate: "12", discount: "5"})

      strings =
        Tax.price_line(%{"qty" => "2", "rate" => "250", "tax_rate" => "12", "discount" => "5"})

      assert Decimal.equal?(atoms.line_total, strings.line_total)
      assert Decimal.equal?(atoms.tax, strings.tax)
    end

    test "totals carry the discount given across all lines" do
      totals =
        Tax.totals(
          [
            %{qty: "2", rate: "1000.00", tax_rate: "18", discount: "10"},
            %{qty: "1", rate: "500.00", tax_rate: "18", discount: "0"}
          ],
          "Tamil Nadu"
        )

      assert Decimal.equal?(totals.subtotal, Decimal.new("2300.00"))
      assert Decimal.equal?(totals.discount_total, Decimal.new("200.00"))
      assert Decimal.equal?(totals.tax_total, Decimal.new("414.00"))
      assert Decimal.equal?(totals.cgst, Decimal.new("207.00"))
      assert Decimal.equal?(totals.sgst, Decimal.new("207.00"))
      assert Decimal.equal?(totals.grand_total, Decimal.new("2714.00"))
    end
  end

  describe "intra_state?/1" do
    test "the home state, in any casing or with stray spacing" do
      assert Tax.intra_state?("Tamil Nadu")
      assert Tax.intra_state?("  tamil nadu ")
      assert Tax.intra_state?("TAMIL NADU")
    end

    test "anywhere else is inter-state" do
      refute Tax.intra_state?("Karnataka")
      refute Tax.intra_state?("Kerala")
    end

    test "no recorded place of supply is treated as local" do
      assert Tax.intra_state?(nil)
      assert Tax.intra_state?("")
    end
  end
end
