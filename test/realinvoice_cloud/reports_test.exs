defmodule RealinvoiceCloud.ReportsTest do
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Reports

  @day ~D[2026-10-05]

  # One supply of each kind GSTR-1 separates, all in October 2026.
  setup do
    registered = customer_fixture(%{name: "Vaanavil, Systems", gstin: "33AABCV1234M1ZG"})

    unregistered_away =
      customer_fixture(%{name: "Kaveri Stores", gstin: nil, place_of_supply: "Karnataka"})

    switch = item_fixture(%{hsn_sac: "8517", rate: "48500.00"})
    cable = item_fixture(%{rate: "1000.00"})

    b2b = invoice_fixture(%{customer_id: registered.id, date: @day, lines: line(switch)})

    # 97,000 + 17,460 IGST: inter-state, unregistered, above ₹1 lakh.
    b2cl =
      invoice_fixture(%{
        customer_id: unregistered_away.id,
        date: @day,
        lines: line(switch),
        cgst: "0.00",
        sgst: "0.00",
        igst: "17460.00"
      })

    counter = invoice_fixture(%{customer_id: nil, date: @day, lines: line(cable)})

    credit_note_fixture(%{
      original_invoice_id: b2b.id,
      date: @day,
      subtotal: "1000.00",
      cgst: "90.00",
      sgst: "90.00",
      grand_total: "1180.00"
    })

    # Outside the period: never reported.
    invoice_fixture(%{date: ~D[2026-09-30]})

    %{b2b: b2b, b2cl: b2cl, counter: counter}
  end

  defp line(item) do
    [
      %{
        item_id: item.id,
        qty: "2",
        rate: item.rate,
        tax_rate: "18",
        line_total: Decimal.mult(2, item.rate)
      }
    ]
  end

  defp report, do: Reports.gstr1(~D[2026-10-01], ~D[2026-10-31])

  test "B2B holds invoices to registered buyers, rate-wise", %{b2b: b2b} do
    assert [row] = report().b2b
    assert row.invoice_no == b2b.invoice_no
    assert row.gstin == "33AABCV1234M1ZG"
    assert row.pos == "33-Tamil Nadu"
    assert Decimal.equal?(row.taxable, Decimal.new("97000.00"))
    assert Decimal.equal?(row.cgst, Decimal.new("8730.00"))
    assert Decimal.equal?(row.igst, 0)
  end

  test "B2CL holds large inter-state sales to unregistered buyers", %{b2cl: b2cl} do
    assert [row] = report().b2cl
    assert row.invoice_no == b2cl.invoice_no
    assert row.pos == "29-Karnataka"
    assert Decimal.equal?(row.igst, Decimal.new("17460.00"))
  end

  test "B2CS consolidates the rest by place of supply and rate" do
    assert [row] = report().b2cs
    assert row.pos == "33-Tamil Nadu"
    assert row.type == "Intra-state"
    assert Decimal.equal?(row.taxable, Decimal.new("2000.00"))
    assert Decimal.equal?(row.rate, 18)
  end

  test "credit notes follow the registration of the invoice they correct" do
    r = report()
    assert [note] = r.cdnr
    assert note.gstin == "33AABCV1234M1ZG"
    assert Decimal.equal?(note.value, Decimal.new("1180.00"))
    assert r.cdnur == []
  end

  test "HSN summary splits B2B and B2C and flags missing codes", %{counter: counter} do
    r = report()

    assert Enum.any?(r.hsn, &(&1.kind == "B2B" and &1.hsn == "8517" and &1.uom == "NOS"))
    assert Enum.any?(r.hsn, &(&1.kind == "B2C" and &1.hsn == "8517"))
    assert Enum.any?(r.hsn, &(&1.kind == "B2C" and &1.hsn == "Missing"))
    assert [%{invoice_no: no}] = r.missing_hsn
    assert no == counter.invoice_no
  end

  test "the summary nets credit notes off the month, from stored totals" do
    assert [month] = report().summary
    assert month.month == "2026-10"
    assert month.invoices == 3
    assert month.credit_notes == 1
    # 97,000 + 97,000 + 2,000 − 1,000
    assert Decimal.equal?(month.taxable, Decimal.new("195000.00"))
  end

  test "derived line tax ties out to what the invoices charged" do
    assert Decimal.equal?(report().reconciliation.difference, 0)
  end

  test "documents issued gives each desk's number range" do
    assert [%{nature: "Invoices for outward supply", desk: "POS-01", total: 3} | _] =
             report().docs
  end

  test "a desk filter narrows every table" do
    r = Reports.gstr1(~D[2026-10-01], ~D[2026-10-31], node: "POS-99")
    assert r.invoice_count == 0
    assert r.b2b == [] and r.summary == []
  end

  test "CSV is Excel-ready: BOM, quoted commas, plain numbers" do
    csv = Reports.csv(report(), "b2b")

    assert String.starts_with?(csv, "﻿GSTIN of recipient,")
    assert csv =~ ~s("Vaanavil, Systems")
    assert csv =~ ",97000.00,"
    assert csv =~ "05-10-2026"
    assert csv =~ "\r\n"
  end

  test "uqc/1 maps units to GST quantity codes" do
    assert Reports.uqc("Kg") == "KGS"
    assert Reports.uqc("Nos") == "NOS"
    assert Reports.uqc("Hrs") == "OTH"
  end
end
