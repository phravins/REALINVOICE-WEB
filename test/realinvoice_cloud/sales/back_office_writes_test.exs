defmodule RealinvoiceCloud.BackOfficeWritesTest do
  @moduledoc """
  What the back office is allowed to write for itself: its own invoices, and its
  own customer book.
  """
  # Not async: raising an invoice broadcasts on the shared billing topic.
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Analytics.Dashboard
  alias RealinvoiceCloud.Sales.Customer
  alias RealinvoiceCloud.Company.FinancialYear
  alias RealinvoiceCloud.Sales.Invoice

  defp raise_invoice(attrs) do
    item = attrs[:item] || item_fixture(%{rate: "1000.00", tax_rate: "18.00"})

    defaults = %{
      date: Date.utc_today(),
      customer_id: nil,
      payment_type: "Cash",
      created_by: "admin@realinvoice.local",
      lines: [%{item_id: item.id, qty: "1", rate: item.rate, tax_rate: item.tax_rate}]
    }

    attrs = Map.merge(defaults, Map.delete(attrs, :item))

    Sales.create_manual_invoice(
      RealinvoiceCloud.AccountsFixtures.scope_for_email(attrs.created_by),
      attrs
    )
  end

  describe "create_manual_invoice/1" do
    test "files the invoice under the cloud desk, never a till's" do
      {:ok, invoice} = raise_invoice(%{})

      assert invoice.store_node_id == Sales.cloud_desk()
      assert invoice.store_node_id == "CLOUD"
      refute Sales.owned_by_desk?(invoice)
    end

    test "totals the lines it was given" do
      item = item_fixture(%{rate: "1000.00", tax_rate: "18.00"})

      {:ok, invoice} =
        raise_invoice(%{
          item: item,
          lines: [%{item_id: item.id, qty: "2", rate: "1000.00", tax_rate: "18.00"}]
        })

      assert Decimal.equal?(invoice.subtotal, Decimal.new("2000.00"))
      assert Decimal.equal?(invoice.cgst, Decimal.new("180.00"))
      assert Decimal.equal?(invoice.sgst, Decimal.new("180.00"))
      assert Decimal.equal?(invoice.grand_total, Decimal.new("2360.00"))
    end

    test "charges IGST when the customer is out of state" do
      customer = customer_fixture(%{place_of_supply: "Karnataka"})

      {:ok, invoice} = raise_invoice(%{customer_id: customer.id})

      assert Decimal.equal?(invoice.igst, Decimal.new("180.00"))
      assert Decimal.equal?(invoice.cgst, Decimal.new("0.00"))
    end

    test "charges CGST and SGST when the customer is in state" do
      customer = customer_fixture(%{place_of_supply: "Tamil Nadu"})

      {:ok, invoice} = raise_invoice(%{customer_id: customer.id})

      assert Decimal.equal?(invoice.cgst, Decimal.new("90.00"))
      assert Decimal.equal?(invoice.igst, Decimal.new("0.00"))
    end

    test "stores the line as charged, not as the catalogue prices it today" do
      item = item_fixture(%{rate: "1000.00", tax_rate: "18.00"})

      {:ok, invoice} =
        raise_invoice(%{
          item: item,
          lines: [%{item_id: item.id, qty: "1", rate: "850.00", tax_rate: "12.00"}]
        })

      assert [line] = invoice.lines
      assert Decimal.equal?(line.rate, Decimal.new("850.00"))
      assert Decimal.equal?(line.tax_rate, Decimal.new("12.00"))
      assert Decimal.equal?(line.line_total, Decimal.new("850.00"))
      assert Decimal.equal?(invoice.grand_total, Decimal.new("952.00"))
    end

    test "records who raised it" do
      {:ok, invoice} = raise_invoice(%{created_by: "ops@osworks.in"})

      assert invoice.created_by == "ops@osworks.in"
    end

    test "numbers its own series, one after another" do
      {:ok, first} = raise_invoice(%{})
      {:ok, second} = raise_invoice(%{})
      {:ok, third} = raise_invoice(%{})

      fy = FinancialYear.label(Date.utc_today())

      assert first.invoice_no == "RI/#{fy}/0001"
      assert second.invoice_no == "RI/#{fy}/0002"
      assert third.invoice_no == "RI/#{fy}/0003"
    end

    test "a desk's numbering cannot collide with the office's" do
      # POS-01 already has RI/<fy>/0001; the office still starts at 0001.
      fy = FinancialYear.label(Date.utc_today())
      invoice_fixture(%{store_node_id: "POS-01", invoice_no: "RI/#{fy}/0001"})

      {:ok, invoice} = raise_invoice(%{})

      assert invoice.invoice_no == "RI/#{fy}/0001"
      assert Repo.aggregate(Invoice, :count) == 2
    end

    test "numbering runs per financial year, restarting on 1 April" do
      {:ok, december} = raise_invoice(%{date: ~D[2025-12-31]})
      # 1 January is still FY 2025-26, so the series carries on...
      {:ok, january} = raise_invoice(%{date: ~D[2026-01-01]})
      {:ok, march} = raise_invoice(%{date: ~D[2026-03-31]})
      # ...and 1 April opens FY 2026-27 at 0001.
      {:ok, april} = raise_invoice(%{date: ~D[2026-04-01]})

      assert december.invoice_no == "RI/25-26/0001"
      assert january.invoice_no == "RI/25-26/0002"
      assert march.invoice_no == "RI/25-26/0003"
      assert april.invoice_no == "RI/26-27/0001"
      # Rule 46(b): no more than 16 characters.
      assert String.length(april.invoice_no) <= 16
    end

    test "a number the office already used is skipped rather than clashing" do
      {:ok, first} = raise_invoice(%{})
      assert first.invoice_no == "RI/#{FinancialYear.label(Date.utc_today())}/0001"

      {:ok, second} = raise_invoice(%{})
      refute second.invoice_no == first.invoice_no
    end

    test "an oddly numbered synced invoice does not derail the count" do
      invoice_fixture(%{store_node_id: Sales.cloud_desk(), invoice_no: "LEGACY-77"})

      {:ok, invoice} = raise_invoice(%{})

      assert invoice.invoice_no == "RI/#{FinancialYear.label(Date.utc_today())}/0001"
    end

    test "broadcasts like any other new invoice" do
      Sales.subscribe()
      {:ok, invoice} = raise_invoice(%{})

      id = invoice.id
      assert_receive {:invoice_created, %Invoice{id: ^id} = broadcast}
      assert [%{item: %{}}] = broadcast.lines
    end

    test "a counter sale keeps no customer" do
      {:ok, invoice} = raise_invoice(%{customer_id: nil})

      assert is_nil(invoice.customer_id)
      assert is_nil(invoice.customer)
    end

    test "refuses an invoice with no lines" do
      assert {:error, changeset} = raise_invoice(%{lines: []})
      assert %{lines: ["can't be blank"]} = errors_on(changeset)
    end

    test "refuses a line with no quantity" do
      item = item_fixture()

      assert {:error, changeset} =
               raise_invoice(%{
                 item: item,
                 lines: [%{item_id: item.id, qty: "0", rate: "10", tax_rate: "5"}]
               })

      assert [%{qty: ["must be greater than 0"]}] = errors_on(changeset).lines
    end

    test "shows up in the list and the dashboard like a synced one" do
      today = Date.utc_today()
      {:ok, invoice} = raise_invoice(%{date: today})

      assert [listed] = Sales.list_invoices()
      assert listed.id == invoice.id

      metrics = Dashboard.metrics(today)
      assert metrics.today.count == 1
      assert Decimal.equal?(metrics.today.revenue, invoice.grand_total)
      assert [%{node: "CLOUD"}] = metrics.by_node
    end

    test "can be filtered to by node, like a desk's" do
      {:ok, invoice} = raise_invoice(%{})
      invoice_fixture(%{store_node_id: "POS-01"})

      assert [found] = Sales.list_invoices(%{"node" => "CLOUD"})
      assert found.id == invoice.id
    end
  end

  describe "next_invoice_no/2" do
    test "starts a desk's series at 0001" do
      assert Sales.next_invoice_no("POS-09", ~D[2026-09-22]) == "RI/26-27/0001"
    end

    test "counts on from the highest number that desk has used" do
      invoice_fixture(%{store_node_id: "POS-09", invoice_no: "RI/26-27/0007"})

      assert Sales.next_invoice_no("POS-09", ~D[2026-09-22]) == "RI/26-27/0008"
    end

    test "is per desk" do
      invoice_fixture(%{store_node_id: "POS-09", invoice_no: "RI/26-27/0007"})

      assert Sales.next_invoice_no("POS-10", ~D[2026-09-22]) == "RI/26-27/0001"
    end
  end

  describe "create_customer/1" do
    test "files the customer under the cloud desk whatever the caller says" do
      {:ok, customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          name: "Karpagam Traders",
          store_node_id: "POS-01"
        })

      assert customer.store_node_id == "CLOUD"
      refute Sales.owned_by_desk?(customer)
    end

    test "keeps the details it was given" do
      {:ok, customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          "name" => "Karpagam Traders",
          "gstin" => "33AABCV1234M1ZG",
          "place_of_supply" => "Tamil Nadu",
          "mobile" => "+91 98400 11223"
        })

      assert customer.name == "Karpagam Traders"
      assert customer.gstin == "33AABCV1234M1ZG"
      assert customer.place_of_supply == "Tamil Nadu"
    end

    test "requires a name" do
      assert {:error, changeset} =
               Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{name: ""})

      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects a GSTIN that is not one" do
      assert {:error, changeset} =
               Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
                 name: "Karpagam Traders",
                 gstin: "NOPE"
               })

      assert %{gstin: ["is not a valid GSTIN"]} = errors_on(changeset)
    end

    test "appears in the customer list" do
      {:ok, customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          name: "Karpagam Traders"
        })

      assert [found] = Sales.list_customers()
      assert found.id == customer.id
    end
  end

  describe "update_customer/2" do
    test "corrects the details" do
      {:ok, customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          name: "Karpagam Traders"
        })

      {:ok, updated} =
        Sales.update_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), customer, %{
          "mobile" => "+91 90000 00000"
        })

      assert updated.mobile == "+91 90000 00000"
    end

    test "never moves a record to another desk" do
      customer = customer_fixture(%{store_node_id: "POS-01"})

      {:ok, updated} =
        Sales.update_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), customer, %{
          "name" => "Renamed",
          "store_node_id" => "CLOUD"
        })

      assert updated.name == "Renamed"
      assert updated.store_node_id == "POS-01"
    end

    test "a desk's record can be corrected, and says whose it is" do
      customer = customer_fixture(%{store_node_id: "POS-02"})

      assert Sales.owned_by_desk?(customer)

      assert {:ok, %Customer{name: "Corrected"}} =
               Sales.update_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), customer, %{
                 "name" => "Corrected"
               })
    end

    test "still validates" do
      customer = customer_fixture()

      assert {:error, changeset} =
               Sales.update_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), customer, %{
                 "name" => ""
               })

      assert %{name: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "list_invoices_for_customer/1" do
    test "returns that customer's invoices, newest first, with credit totals" do
      customer = customer_fixture()
      old = invoice_fixture(%{customer_id: customer.id, date: ~D[2026-09-01]})
      recent = invoice_fixture(%{customer_id: customer.id, date: ~D[2026-09-20]})
      invoice_fixture(%{})

      credit_note_fixture(%{original_invoice_id: old.id, grand_total: "100.00"})

      assert [first, second] = Sales.list_invoices_for_customer(customer.id)
      assert first.id == recent.id
      assert second.id == old.id
      assert Decimal.equal?(Sales.credited_total(second), Decimal.new("100.00"))
    end
  end
end
