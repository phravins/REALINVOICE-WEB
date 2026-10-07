defmodule RealinvoiceCloud.ReceiptsTest do
  use RealinvoiceCloud.DataCase, async: true

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Sales.Receipts
  alias RealinvoiceCloud.Sales.Receivables

  setup do
    customer = customer_fixture(%{credit_days: 30})
    # 2 x 48,500 + 18% = 1,14,460
    invoice = invoice_fixture(%{customer_id: customer.id, payment_type: "Credit"})
    %{customer: customer, invoice: invoice}
  end

  test "a credit sale is receivable until receipts settle it", %{customer: c, invoice: i} do
    assert [row] = Receivables.open_items()
    assert Decimal.equal?(row.outstanding, i.grand_total)

    {:ok, receipt} = receive_money(c, i, "100000")
    assert receipt.number =~ ~r|^RC/\d\d-\d\d/0001$|
    assert [row] = Receivables.open_items()
    assert Decimal.equal?(row.outstanding, Decimal.sub(i.grand_total, 100_000))

    {:ok, _} = receive_money(c, i, Decimal.sub(i.grand_total, 100_000))
    assert Receivables.open_items() == []
  end

  test "a counter sale is never receivable", %{customer: c} do
    invoice_fixture(%{customer_id: c.id, payment_type: "UPI"})
    assert [%{invoice: %{payment_type: "Credit"}}] = Receivables.open_items()
  end

  test "allocations cannot exceed the outstanding or the amount received", %{
    customer: c,
    invoice: i
  } do
    assert {:error, :over_allocated} = receive_money(c, i, "200000")

    assert {:error, :over_allocated} =
             Receipts.create_receipt(owner_scope(), %{
               customer_id: c.id,
               date: Date.utc_today(),
               mode: "Cash",
               amount: "10",
               allocations: [%{invoice_id: i.id, amount: "20"}]
             })
  end

  test "another customer's invoice cannot be settled", %{invoice: i} do
    other = customer_fixture()
    assert {:error, :over_allocated} = receive_money(other, i, "10")
  end

  test "the unallocated part stays on account", %{customer: c} do
    {:ok, _} =
      Receipts.create_receipt(owner_scope(), %{
        customer_id: c.id,
        date: Date.utc_today(),
        mode: "Bank",
        amount: "5000",
        allocations: []
      })

    assert Decimal.equal?(Receivables.on_account(c.id), 5000)
  end

  test "billing staff may record receipts; only the owner cancels them", %{
    customer: c,
    invoice: i
  } do
    assert {:error, :forbidden} = receive_money(c, i, "1", scope_fixture("purchase"))
    {:ok, receipt} = receive_money(c, i, "1", scope_fixture("billing"))

    assert {:error, :forbidden} = Receipts.cancel_receipt(scope_fixture("billing"), receipt, "x")
    assert {:ok, _} = Receipts.cancel_receipt(owner_scope(), receipt, "Cheque bounced")
    assert [row] = Receivables.open_items()
    assert Decimal.equal?(row.outstanding, i.grand_total)
  end

  test "ageing follows the customer's credit days", %{customer: c} do
    invoice_fixture(%{
      customer_id: c.id,
      payment_type: "Credit",
      date: Date.add(Date.utc_today(), -100)
    })

    rows = Receivables.open_items()

    assert Enum.any?(rows, &(&1.bucket == :d90 and &1.days_overdue == 70))
    assert Enum.any?(rows, &(&1.bucket == :current))
  end

  defp receive_money(customer, invoice, amount, scope \\ owner_scope()) do
    Receipts.create_receipt(scope, %{
      customer_id: customer.id,
      date: Date.utc_today(),
      mode: "UPI",
      amount: amount,
      allocations: [%{invoice_id: invoice.id, amount: amount}]
    })
  end
end
