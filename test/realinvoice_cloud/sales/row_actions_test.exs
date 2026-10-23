defmodule RealinvoiceCloud.BillingRowActionsTest do
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Catalogue
  alias RealinvoiceCloud.Sales.Invoice
  alias RealinvoiceCloud.Sales.InvoiceLine

  test "deleting an unused customer and item removes them" do
    customer = customer_fixture()
    item = item_fixture()

    assert {:ok, _} =
             Sales.delete_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), customer)

    assert {:ok, _} = Catalogue.delete_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), item)
    refute Repo.get(Sales.Customer, customer.id)
    refute Repo.get(RealinvoiceCloud.Catalogue.Item, item.id)
  end

  test "referenced customers and items cannot be deleted" do
    customer = customer_fixture()
    invoice = invoice_fixture(%{customer_id: customer.id})

    assert {:error, _} =
             Sales.delete_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), customer)

    assert {:error, _} =
             Catalogue.delete_item(
               RealinvoiceCloud.AccountsFixtures.owner_scope(),
               invoice.lines |> hd() |> Map.fetch!(:item)
             )

    assert Repo.get(Sales.Customer, customer.id)
    assert Sales.get_invoice!(invoice.id).customer_id == customer.id
  end

  test "credit-note item references prevent item deletion" do
    note = credit_note_fixture()

    assert {:error, _} =
             Catalogue.delete_item(
               RealinvoiceCloud.AccountsFixtures.owner_scope(),
               hd(note.lines).item
             )
  end

  test "an office invoice is cancelled, never deleted, and the cancellation is audited" do
    invoice = invoice_fixture(%{store_node_id: Sales.cloud_desk()})
    line_id = hd(invoice.lines).id
    Sales.subscribe()

    assert {:ok, cancelled} =
             Sales.cancel_invoice(
               RealinvoiceCloud.AccountsFixtures.owner_scope(),
               invoice,
               "Duplicate"
             )

    assert cancelled.status == "cancelled"
    assert cancelled.cancel_reason == "Duplicate"
    assert_receive {:invoice_updated, %{id: id}}
    assert id == invoice.id
    assert Repo.get(Invoice, id)
    assert Repo.get(InvoiceLine, line_id)

    assert [%{action: "invoice.cancel"}] =
             RealinvoiceCloud.Audit.list_events(%{action: "invoice.cancel"})
  end

  test "the owner can cancel a desk invoice; it is kept, marked cancelled" do
    owner = RealinvoiceCloud.AccountsFixtures.owner_scope()
    desk = invoice_fixture(%{store_node_id: "POS-01"})

    assert {:ok, cancelled} = Sales.cancel_invoice(owner, desk, "Raised twice at the till")
    assert cancelled.status == "cancelled"
    assert Repo.get!(Invoice, desk.id).cancel_reason == "Raised twice at the till"
  end

  test "an invoice that receipts have settled cannot be cancelled" do
    owner = RealinvoiceCloud.AccountsFixtures.owner_scope()
    customer = customer_fixture()
    invoice = invoice_fixture(%{customer_id: customer.id, payment_type: "Credit"})

    {:ok, _} =
      RealinvoiceCloud.Sales.Receipts.create_receipt(owner, %{
        customer_id: customer.id,
        date: Date.utc_today(),
        mode: "Cash",
        amount: "10",
        allocations: [%{invoice_id: invoice.id, amount: "10"}]
      })

    assert {:error, :has_receipts} = Sales.cancel_invoice(owner, invoice, "x")
  end

  test "cancelling is refused without a reason, for credited ones and non-owners" do
    owner = RealinvoiceCloud.AccountsFixtures.owner_scope()
    office = invoice_fixture(%{store_node_id: Sales.cloud_desk()})

    assert {:error, :reason_required} = Sales.cancel_invoice(owner, office, " ")

    assert {:error, :forbidden} =
             Sales.cancel_invoice(
               RealinvoiceCloud.AccountsFixtures.scope_fixture("billing"),
               office,
               "x"
             )

    credit_note_fixture(%{original_invoice_id: office.id})
    assert {:error, :credited} = Sales.cancel_invoice(owner, Sales.get_invoice!(office.id), "x")
  end

  test "desk invoice corrections preserve figures, lines and identity" do
    invoice = invoice_fixture(%{grand_total: "123.45"})
    Sales.subscribe()

    assert {:ok, saved} =
             Sales.update_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), invoice, %{
               payment_type: "UPI",
               notes: "Corrected reference",
               grand_total: "0",
               store_node_id: "CLOUD",
               invoice_no: "tampered",
               created_by: "tampered",
               lines: [%{item_id: hd(invoice.lines).item_id, qty: "99", rate: "1", tax_rate: "0"}]
             })

    assert saved.payment_type == "UPI"
    assert saved.notes == "Corrected reference"
    assert saved.invoice_no == invoice.invoice_no
    assert saved.store_node_id == invoice.store_node_id
    assert saved.created_by == invoice.created_by
    assert saved.lines == invoice.lines
    assert Decimal.equal?(saved.grand_total, invoice.grand_total)
    assert_receive {:invoice_updated, %{id: id}}
    assert id == invoice.id
  end

  test "office invoice edits reprice lines and a changed place of supply" do
    item = item_fixture(%{rate: "100", tax_rate: "18"})
    customer = customer_fixture(%{place_of_supply: "Karnataka"})

    {:ok, invoice} =
      Sales.create_manual_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
        payment_type: "Cash",
        lines: [%{item_id: item.id, qty: "1", rate: "100", tax_rate: "18"}]
      })

    assert {:ok, saved} =
             Sales.update_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), invoice, %{
               customer_id: customer.id,
               lines: [%{item_id: item.id, qty: "2", rate: "100", tax_rate: "18", discount: "10"}]
             })

    assert saved.invoice_no == invoice.invoice_no
    assert Decimal.equal?(saved.subtotal, Decimal.new("180"))
    assert Decimal.equal?(saved.igst, Decimal.new("32.40"))
    assert Decimal.equal?(saved.cgst, 0)
    # 212.40, rounded to the rupee for payment.
    assert Decimal.equal?(saved.grand_total, Decimal.new("212.00"))
    assert Decimal.equal?(saved.round_off, Decimal.new("-0.40"))
    assert length(saved.lines) == 1
  end

  test "office invoices with credits cannot be repriced, even with a stale record" do
    {:ok, invoice} =
      Sales.create_manual_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
        payment_type: "Cash",
        lines: [%{item_id: item_fixture().id, qty: "1", rate: "100", tax_rate: "18"}]
      })

    credit_note_fixture(%{original_invoice_id: invoice.id})

    assert {:ok, saved} =
             Sales.update_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), invoice, %{
               notes: "Updated",
               lines: []
             })

    assert saved.notes == "Updated"
    assert saved.lines == invoice.lines
    assert Decimal.equal?(saved.grand_total, invoice.grand_total)
  end

  test "invalid edits roll back without losing existing lines" do
    {:ok, invoice} =
      Sales.create_manual_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
        date: ~D[2026-10-01],
        payment_type: "Cash",
        lines: [%{item_id: item_fixture().id, qty: "1", rate: "100", tax_rate: "18"}]
      })

    assert {:error, _} =
             Sales.update_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), invoice, %{
               due_date: "2026-09-01",
               lines: []
             })

    saved = Sales.get_invoice!(invoice.id)
    assert saved.lines == invoice.lines
    assert saved.due_date == nil
  end
end
