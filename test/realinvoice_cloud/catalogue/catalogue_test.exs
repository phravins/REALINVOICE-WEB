defmodule RealinvoiceCloud.CatalogueAndExtrasTest do
  # Not async: raising an invoice broadcasts on the shared billing topic.
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Catalogue

  describe "create_item/1" do
    test "files the item under the cloud desk whatever the caller says" do
      {:ok, item} =
        Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          "item_code" => "SW-24P",
          "description" => "24-port PoE Switch",
          "rate" => "18000.00",
          "tax_rate" => "18",
          "uom" => "Nos",
          "hsn_sac" => "85176290",
          "store_node_id" => "POS-01"
        })

      assert item.store_node_id == "CLOUD"
      refute Sales.owned_by_desk?(item)
      assert Decimal.equal?(item.rate, Decimal.new("18000.00"))
    end

    test "requires a code, a rate and a tax rate" do
      assert {:error, changeset} =
               Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{})

      errors = errors_on(changeset)

      assert errors[:item_code] == ["can't be blank"]
      assert errors[:rate] == ["can't be blank"]
      assert errors[:tax_rate] == ["can't be blank"]
    end

    test "requires an HSN/SAC code on the office's own items" do
      assert {:error, changeset} =
               Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
                 item_code: "SW-9",
                 rate: "1",
                 tax_rate: "18"
               })

      assert errors_on(changeset)[:hsn_sac] == ["is required on a tax invoice"]
    end

    test "accepts only a 4, 6 or 8 digit HSN/SAC" do
      for bad <- ["851", "85176", "8517629012", "85A7"] do
        assert {:error, changeset} =
                 Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
                   item_code: "SW-#{bad}",
                   rate: "1",
                   tax_rate: "18",
                   hsn_sac: bad
                 })

        assert errors_on(changeset)[:hsn_sac] == ["must be 4, 6 or 8 digits"]
      end

      for good <- ["8517", "851762", "85176290", "9983 14"] do
        assert {:ok, item} =
                 Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
                   item_code: "OK-#{good}",
                   rate: "1",
                   tax_rate: "18",
                   hsn_sac: good
                 })

        assert item.hsn_sac == String.replace(good, " ", "")
      end
    end

    test "a desk's item without an HSN still syncs" do
      assert %{hsn_sac: nil} = item_fixture(%{store_node_id: "POS-01"})
    end

    test "codes are unique within the office catalogue" do
      {:ok, _} =
        Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          item_code: "SW-1",
          rate: "1",
          tax_rate: "18",
          hsn_sac: "8517"
        })

      assert {:error, changeset} =
               Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
                 item_code: "SW-1",
                 rate: "2",
                 tax_rate: "18",
                 hsn_sac: "8517"
               })

      assert %{store_node_id: ["already exists on this billing desk"]} = errors_on(changeset)
    end

    test "a desk's code does not block the same code in the office" do
      item_fixture(%{item_code: "SW-1", store_node_id: "POS-01"})

      assert {:ok, _} =
               Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
                 item_code: "SW-1",
                 rate: "1",
                 tax_rate: "18",
                 hsn_sac: "8517"
               })
    end
  end

  describe "update_item/2" do
    test "corrects the item but never moves it to another desk" do
      item = item_fixture(%{store_node_id: "POS-02"})

      {:ok, updated} =
        Catalogue.update_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), item, %{
          "rate" => "999.00",
          "store_node_id" => "CLOUD"
        })

      assert Decimal.equal?(updated.rate, Decimal.new("999.00"))
      assert updated.store_node_id == "POS-02"
      assert Sales.owned_by_desk?(updated)
    end

    test "an invoiced line keeps the rate it was charged at" do
      item = item_fixture(%{rate: "1000.00", tax_rate: "18.00"})
      invoice = invoice_fixture(%{lines: [line_for(item)]})

      {:ok, _} =
        Catalogue.update_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), item, %{
          "rate" => "5.00"
        })

      [line] = Sales.get_invoice!(invoice.id).lines
      assert Decimal.equal?(line.rate, Decimal.new("1000.00"))
    end
  end

  defp line_for(item) do
    %{item_id: item.id, qty: "1", rate: item.rate, tax_rate: item.tax_rate, line_total: item.rate}
  end

  test "create_customer/2 records who added the customer, and editing cannot change it" do
    {:ok, customer} =
      Sales.create_customer(
        RealinvoiceCloud.AccountsFixtures.scope_for_email("anitha@osworks.in"),
        %{name: "Karpagam Traders"}
      )

    assert customer.created_by == "anitha@osworks.in"

    {:ok, customer} =
      Sales.update_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), customer, %{
        "created_by" => "someone@else.in"
      })

    assert customer.created_by == "anitha@osworks.in"
  end

  describe "invoice extras" do
    setup do
      %{item: item_fixture(%{rate: "1000.00", tax_rate: "18.00"})}
    end

    defp raise_invoice(item, attrs) do
      Sales.create_manual_invoice(
        RealinvoiceCloud.AccountsFixtures.owner_scope(),
        Map.merge(
          %{
            payment_type: "Cash",
            lines: [%{item_id: item.id, qty: "2", rate: "1000.00", tax_rate: "18.00"}]
          },
          attrs
        )
      )
    end

    test "a line discount is stored and comes off before tax", %{item: item} do
      {:ok, invoice} =
        raise_invoice(item, %{
          lines: [
            %{item_id: item.id, qty: "2", rate: "1000.00", tax_rate: "18.00", discount: "10"}
          ]
        })

      [line] = invoice.lines
      assert Decimal.equal?(line.discount, Decimal.new("10"))
      assert Decimal.equal?(line.line_total, Decimal.new("1800.00"))
      assert Decimal.equal?(invoice.subtotal, Decimal.new("1800.00"))
      assert Decimal.equal?(invoice.cgst, Decimal.new("162.00"))
      assert Decimal.equal?(invoice.sgst, Decimal.new("162.00"))
      assert Decimal.equal?(invoice.grand_total, Decimal.new("2124.00"))
    end

    test "due date, reference and notes are kept", %{item: item} do
      today = Date.utc_today()

      {:ok, invoice} =
        raise_invoice(item, %{
          date: Date.to_iso8601(today),
          due_date: Date.to_iso8601(Date.add(today, 30)),
          reference_no: "PO-4471",
          notes: "NEFT to OSWORKS, HDFC 0001"
        })

      assert invoice.due_date == Date.add(today, 30)
      assert invoice.reference_no == "PO-4471"
      assert invoice.notes == "NEFT to OSWORKS, HDFC 0001"
    end

    test "blank extras are stored as nothing, not empty strings", %{item: item} do
      {:ok, invoice} = raise_invoice(item, %{due_date: "", reference_no: " ", notes: ""})

      assert invoice.due_date == nil
      assert invoice.reference_no == nil
      assert invoice.notes == nil
    end

    test "an invoice cannot fall due before it was issued", %{item: item} do
      today = Date.utc_today()

      assert {:error, changeset} =
               raise_invoice(item, %{
                 date: Date.to_iso8601(today),
                 due_date: Date.to_iso8601(Date.add(today, -1))
               })

      assert %{due_date: ["cannot be before the invoice date"]} = errors_on(changeset)
    end

    test "a discount over 100% is refused", %{item: item} do
      assert {:error, changeset} =
               raise_invoice(item, %{
                 lines: [
                   %{item_id: item.id, qty: "1", rate: "10", tax_rate: "5", discount: "150"}
                 ]
               })

      assert [%{discount: [_]} | _] = errors_on(changeset).lines
    end
  end
end
