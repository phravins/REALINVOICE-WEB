defmodule RealinvoiceCloud.PurchasesTest do
  use RealinvoiceCloud.DataCase, async: true

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.Payables

  describe "vendors" do
    test "a GSTIN fills the state and PAN and must pass its check digit" do
      {:ok, vendor} =
        Purchases.create_vendor(owner_scope(), %{name: "Kaveri", gstin: "29AAGCB7383J1Z4"})

      assert vendor.state == "Karnataka"
      assert vendor.pan == "AAGCB7383J"

      assert {:error, cs} =
               Purchases.create_vendor(owner_scope(), %{name: "Bad", gstin: "29AAGCB7383J1Z5"})

      assert %{gstin: [_]} = errors_on(cs)
    end

    test "only purchase staff and the owner may add one" do
      assert {:error, :forbidden} =
               Purchases.create_vendor(scope_fixture("billing"), %{name: "X", state: "Kerala"})

      assert {:ok, _} =
               Purchases.create_vendor(scope_fixture("purchase"), %{name: "X", state: "Kerala"})
    end
  end

  describe "bills" do
    test "a vendor in the home state is charged CGST + SGST, rounded to the rupee" do
      bill = bill_fixture()

      assert Decimal.equal?(bill.subtotal, 1000)
      assert Decimal.equal?(bill.cgst, 90)
      assert Decimal.equal?(bill.sgst, 90)
      assert Decimal.equal?(bill.igst, 0)
      assert Decimal.equal?(bill.grand_total, 1180)
      assert bill.reference =~ ~r|^PB/\d\d-\d\d/0001$|
    end

    test "an out-of-state vendor is charged IGST" do
      bill = bill_fixture(%{vendor: vendor_fixture(%{state: "Karnataka"})})
      assert Decimal.equal?(bill.igst, 180)
      assert Decimal.equal?(bill.cgst, 0)
    end

    test "the same vendor bill number is refused twice in a financial year" do
      vendor = vendor_fixture()
      bill_fixture(%{vendor: vendor, bill_no: "INV/77"})

      assert_raise MatchError, fn -> bill_fixture(%{vendor: vendor, bill_no: "inv / 77"}) end
    end

    test "a bill with payments cannot be edited or cancelled" do
      bill = bill_fixture()
      pay(bill, "500")

      assert {:error, :has_payments} = Purchases.cancel_bill(owner_scope(), bill, "wrong")
      assert {:error, :has_payments} = Purchases.update_bill(owner_scope(), bill, %{notes: "x"})
    end

    test "a cancelled bill drops out of payables" do
      bill = bill_fixture()
      {:ok, _} = Purchases.cancel_bill(owner_scope(), bill, "Entered twice")
      assert Payables.open_items() == []
    end
  end

  describe "payments" do
    test "settle bills, never beyond what is owed or what was paid" do
      bill = bill_fixture()

      assert {:error, :over_allocated} = pay(bill, "2000")

      {:ok, _} = pay(bill, "1000")
      [row] = Payables.open_items()
      assert Decimal.equal?(row.outstanding, 180)

      assert {:error, :over_allocated} = pay(bill, "500")
    end

    test "cannot settle another vendor's bill" do
      bill = bill_fixture()
      other = vendor_fixture()

      assert {:error, :over_allocated} =
               Purchases.create_payment(owner_scope(), %{
                 vendor_id: other.id,
                 date: Date.utc_today(),
                 mode: "Bank",
                 amount: "100",
                 allocations: [%{purchase_bill_id: bill.id, amount: "100"}]
               })
    end

    test "TDS deducted counts towards settling the bill" do
      bill = bill_fixture()

      {:ok, _} =
        Purchases.create_payment(owner_scope(), %{
          vendor_id: bill.vendor_id,
          date: Date.utc_today(),
          mode: "Bank",
          amount: "1160",
          tds_amount: "20",
          allocations: [%{purchase_bill_id: bill.id, amount: "1180"}]
        })

      assert Payables.open_items() == []
    end

    test "a cancelled payment re-opens its bill (owner only)" do
      bill = bill_fixture()
      {:ok, payment} = pay(bill, "1180")
      assert Payables.open_items() == []

      assert {:error, :forbidden} =
               Purchases.cancel_payment(scope_fixture("purchase"), payment, "x")

      {:ok, _} = Purchases.cancel_payment(owner_scope(), payment, "Bounced")
      assert [_] = Payables.open_items()
    end
  end

  test "payables age by due date" do
    vendor = vendor_fixture(%{payment_terms_days: 0})
    bill_fixture(%{vendor: vendor, bill_date: Date.add(Date.utc_today(), -45)})

    assert [%{bucket: :d60, days_overdue: 45}] = Payables.open_items()
  end

  defp pay(bill, amount) do
    Purchases.create_payment(owner_scope(), %{
      vendor_id: bill.vendor_id,
      date: Date.utc_today(),
      mode: "Bank",
      amount: amount,
      allocations: [%{purchase_bill_id: bill.id, amount: amount}]
    })
  end
end
