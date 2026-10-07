defmodule RealinvoiceCloud.DashboardAnalyticsTest do
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Billing

  @today ~D[2026-10-07]

  test "the daily series is gap-filled and every figure is net of credits" do
    card = invoice_fixture(%{date: @today, payment_type: "Card", grand_total: "1000.00"})
    invoice_fixture(%{date: Date.add(@today, -3), payment_type: "Cash", grand_total: "400.00"})

    credit_note_fixture(%{original_invoice_id: card.id, date: @today, grand_total: "250.00"})

    data = Billing.dashboard_analytics(:d7, @today)

    assert length(data.series) == 14
    assert List.last(data.series).date == @today
    assert Decimal.equal?(List.last(data.series).net, Decimal.new("750.00"))
    assert Decimal.equal?(Enum.at(data.series, -2).net, 0)
    assert Decimal.equal?(data.totals.revenue, Decimal.new("1150.00"))

    # A refund comes off the payment mode of the invoice it corrects.
    card_row = Enum.find(data.by_payment, &(&1.label == "Card"))
    assert Decimal.equal?(card_row.net, Decimal.new("750.00"))
  end

  test "the previous period is the same length, immediately before" do
    invoice_fixture(%{date: Date.add(@today, -10), grand_total: "500.00"})
    invoice_fixture(%{date: @today, grand_total: "1000.00"})

    data = Billing.dashboard_analytics(:d7, @today)

    assert data.from == Date.add(@today, -6)
    assert Decimal.equal?(data.previous.revenue, Decimal.new("500.00"))
  end

  test "This FY runs from 1 April" do
    data = Billing.dashboard_analytics(:fy, @today)
    assert data.from == ~D[2026-04-01]
    assert length(data.series) == Date.diff(@today, ~D[2026-04-01]) + 1
  end

  test "B2B and B2C are split by whether the buyer has a GSTIN" do
    registered = customer_fixture()
    invoice_fixture(%{date: @today, customer_id: registered.id, grand_total: "800.00"})
    invoice_fixture(%{date: @today, customer_id: nil, grand_total: "200.00"})

    data = Billing.dashboard_analytics(:today, @today)

    assert %{net: b2b} = Enum.find(data.registration, &String.starts_with?(&1.label, "B2B"))
    assert %{net: b2c} = Enum.find(data.registration, &String.starts_with?(&1.label, "B2C"))
    assert Decimal.equal?(b2b, Decimal.new("800.00"))
    assert Decimal.equal?(b2c, Decimal.new("200.00"))
    assert [%{label: "Vaanavil Systems Pvt Ltd"} | _] = data.top_customers
  end

  test "output GST is charged tax less tax credited back" do
    invoice = invoice_fixture(%{date: @today})

    credit_note_fixture(%{
      original_invoice_id: invoice.id,
      date: @today,
      cgst: "10.00",
      sgst: "10.00",
      grand_total: "20.00",
      subtotal: "0.00"
    })

    data = Billing.dashboard_analytics(:today, @today)

    assert Decimal.equal?(data.gst.cgst, Decimal.sub(invoice.cgst, 10))

    assert Decimal.equal?(
             data.gst.total,
             Decimal.sub(Decimal.add(invoice.cgst, invoice.sgst), 20)
           )
  end
end
