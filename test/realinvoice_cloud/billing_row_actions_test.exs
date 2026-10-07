defmodule RealinvoiceCloud.BillingRowActionsTest do
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Billing
  alias RealinvoiceCloud.Billing.Invoice
  alias RealinvoiceCloud.Billing.InvoiceLine

  test "deleting an unused customer and item removes them" do
    customer = customer_fixture()
    item = item_fixture()
    assert {:ok, _} = Billing.delete_customer(customer)
    assert {:ok, _} = Billing.delete_item(item)
    refute Repo.get(Billing.Customer, customer.id)
    refute Repo.get(Billing.Item, item.id)
  end

  test "referenced customers and items cannot be deleted" do
    customer = customer_fixture()
    invoice = invoice_fixture(%{customer_id: customer.id})
    assert {:error, _} = Billing.delete_customer(customer)
    assert {:error, _} = Billing.delete_item(invoice.lines |> hd() |> Map.fetch!(:item))
    assert Repo.get(Billing.Customer, customer.id)
    assert Billing.get_invoice!(invoice.id).customer_id == customer.id
  end

  test "credit-note item references prevent item deletion" do
    note = credit_note_fixture()
    assert {:error, _} = Billing.delete_item(hd(note.lines).item)
  end

  test "deleting an invoice cascades lines and broadcasts" do
    invoice = invoice_fixture()
    line_id = hd(invoice.lines).id
    Billing.subscribe()
    assert {:ok, _} = Billing.delete_invoice(invoice)
    assert_receive {:invoice_deleted, %{id: id}}
    assert id == invoice.id
    refute Repo.get(Invoice, id)
    refute Repo.get(InvoiceLine, line_id)
  end

  test "invoices with credit notes are protected" do
    invoice = invoice_fixture()
    credit_note_fixture(%{original_invoice_id: invoice.id})
    assert {:error, _} = Billing.delete_invoice(invoice)
    assert Repo.get(Invoice, invoice.id)
    assert Repo.get(InvoiceLine, hd(invoice.lines).id)
  end

  test "desk invoice corrections preserve figures, lines and identity" do
    invoice = invoice_fixture(%{grand_total: "123.45"})
    Billing.subscribe()

    assert {:ok, saved} =
             Billing.update_invoice(invoice, %{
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
      Billing.create_manual_invoice(%{
        payment_type: "Cash",
        lines: [%{item_id: item.id, qty: "1", rate: "100", tax_rate: "18"}]
      })

    assert {:ok, saved} =
             Billing.update_invoice(invoice, %{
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
      Billing.create_manual_invoice(%{
        payment_type: "Cash",
        lines: [%{item_id: item_fixture().id, qty: "1", rate: "100", tax_rate: "18"}]
      })

    credit_note_fixture(%{original_invoice_id: invoice.id})
    assert {:ok, saved} = Billing.update_invoice(invoice, %{notes: "Updated", lines: []})
    assert saved.notes == "Updated"
    assert saved.lines == invoice.lines
    assert Decimal.equal?(saved.grand_total, invoice.grand_total)
  end

  test "invalid edits roll back without losing existing lines" do
    {:ok, invoice} =
      Billing.create_manual_invoice(%{
        date: ~D[2026-10-01],
        payment_type: "Cash",
        lines: [%{item_id: item_fixture().id, qty: "1", rate: "100", tax_rate: "18"}]
      })

    assert {:error, _} = Billing.update_invoice(invoice, %{due_date: "2026-09-01", lines: []})
    saved = Billing.get_invoice!(invoice.id)
    assert saved.lines == invoice.lines
    assert saved.due_date == nil
  end
end
