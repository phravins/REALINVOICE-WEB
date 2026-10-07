defmodule RealinvoiceCloudWeb.FormsLiveTest do
  @moduledoc """
  The three create forms and the arithmetic each one shows as you type.
  """
  use RealinvoiceCloudWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Catalogue

  setup %{conn: conn} do
    user = user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  describe "item form" do
    test "adds an item to the office catalogue", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/items/new")

      params = %{
        "item" => %{
          "item_code" => "SW-24P",
          "description" => "24-port PoE Switch",
          "uom" => "Nos",
          "hsn_sac" => "85176290",
          "rate" => "18000.00",
          "tax_rate" => "18"
        }
      }

      assert {:error, {:live_redirect, %{to: "/items"}}} =
               lv |> form("#item-form", params) |> render_submit()

      assert [item] = Catalogue.list_items()
      assert item.item_code == "SW-24P"
      assert item.store_node_id == "CLOUD"
    end

    test "shows the price with GST as the rate is typed", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/items/new")
      assert html =~ "Enter a rate to see the price with GST"

      lv
      |> form("#item-form", %{"item" => %{"rate" => "18000", "tax_rate" => "18"}})
      |> render_change()

      preview = lv |> element("#price-preview") |> render()
      # 18,000 + 18% = 21,240
      assert preview =~ "₹21,240.00"
      assert preview =~ "₹3,240.00 GST"
    end

    test "offers only the GST slabs", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/items/new")

      for slab <- ~w(0 0.25 3 5 12 18 28) do
        assert has_element?(
                 lv,
                 ~s{#item-form select[name="item[tax_rate]"] option[value="#{slab}"]}
               )
      end

      refute has_element?(lv, ~s{#item-form select[name="item[tax_rate]"] option[value="15"]})
    end

    test "keeps an odd synced rate selectable when editing", %{conn: conn} do
      item = item_fixture(%{tax_rate: "15.00", store_node_id: "POS-01"})

      {:ok, lv, html} = live(conn, ~p"/items/#{item}/edit")

      assert has_element?(lv, ~s{select[name="item[tax_rate]"] option[value="15"][selected]})
      assert html =~ "This item belongs to POS-01"
    end

    test "reports a missing code instead of saving", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/items/new")

      html =
        lv
        |> form("#item-form", %{"item" => %{"item_code" => "", "rate" => "10"}})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert Catalogue.list_items() == []
    end

    test "is reachable from the items list", %{conn: conn} do
      item = item_fixture()
      {:ok, lv, _html} = live(conn, ~p"/items")

      assert has_element?(lv, ~s{a[href="/items/new"]})
      assert has_element?(lv, ~s{a[href="/items/#{item.id}/edit"]})
    end
  end

  describe "customer form" do
    test "fills the state from a GSTIN and shows the tax that applies", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      html =
        lv
        |> form("#customer-form", %{
          "customer" => %{"name" => "Nandhini", "gstin" => "29AACCN5678K1ZS"}
        })
        |> render_change()

      assert has_element?(
               lv,
               ~s{select[name="customer[place_of_supply]"] option[value="Karnataka"][selected]}
             )

      assert html =~ "PAN AACCN5678K"
      assert lv |> element("#tax-treatment") |> render() =~ "IGST"
    end

    test "does not overwrite a state the user chose", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      lv
      |> form("#customer-form", %{"customer" => %{"place_of_supply" => "Kerala"}})
      |> render_change()

      html =
        lv
        |> form("#customer-form", %{
          "customer" => %{"place_of_supply" => "Kerala", "gstin" => "33AABCV1234M1ZG"}
        })
        |> render_change()

      assert has_element?(lv, ~s{option[value="Kerala"][selected]})
      assert html =~ "The GSTIN is registered in Tamil Nadu"
    end

    test "a home-state customer is CGST + SGST", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      lv
      |> form("#customer-form", %{"customer" => %{"place_of_supply" => "Tamil Nadu"}})
      |> render_change()

      assert lv |> element("#tax-treatment") |> render() =~ "CGST + SGST"
    end

    test "records who added the customer", %{conn: conn, user: user} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      lv
      |> form("#customer-form", %{
        "customer" => %{"name" => "Karpagam Traders", "place_of_supply" => "Tamil Nadu"}
      })
      |> render_submit()

      assert [customer] = Sales.list_customers()
      assert customer.created_by == user.email
      assert customer.place_of_supply == "Tamil Nadu"
    end

    test "offers every state from the canonical list", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      assert has_element?(lv, ~s{option[value="Tamil Nadu"]})
      assert has_element?(lv, ~s{option[value="Ladakh"]})
    end
  end

  describe "invoice form" do
    setup do
      %{item: item_fixture(%{description: "Rack PDU", rate: "1000.00", tax_rate: "18.00"})}
    end

    defp line(item, extra \\ %{}) do
      %{"lines" => %{"0" => Map.merge(%{"item_id" => to_string(item.id), "qty" => "2"}, extra)}}
    end

    test "takes a discount off before tax", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")
      lv |> form("#invoice-form", line(item)) |> render_change()
      lv |> form("#invoice-form", line(item, %{"discount" => "10"})) |> render_change()

      assert lv |> element("#discount-total") |> render() =~ "₹200.00"
      assert lv |> element("#taxable-value") |> render() =~ "₹1,800.00"
      assert lv |> element("#cgst") |> render() =~ "₹162.00"
      assert lv |> element("#sgst") |> render() =~ "₹162.00"
      assert lv |> element("#grand-total") |> render() =~ "₹2,124.00"
    end

    test "spells the total out in words", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")
      lv |> form("#invoice-form", line(item)) |> render_change()

      assert lv |> element("#amount-in-words") |> render() =~
               "Rupees Two Thousand Three Hundred Sixty Only"
    end

    test "payment terms set the due date", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")
      today = Date.utc_today()

      lv |> form("#invoice-form", Map.put(line(item), "terms", "30")) |> render_change()

      assert has_element?(lv, ~s{#invoice-due[value="#{Date.to_iso8601(Date.add(today, 30))}"]})
    end

    test "moving the invoice date moves the due date with it", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")
      lv |> form("#invoice-form", Map.put(line(item), "terms", "15")) |> render_change()

      lv
      |> form(
        "#invoice-form",
        line(item) |> Map.put("terms", "15") |> Map.put("date", "2026-10-01")
      )
      |> render_change()

      assert has_element?(lv, ~s{#invoice-due[value="2026-10-16"]})
    end

    test "typing a due date by hand switches the terms to custom", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")
      due = Date.utc_today() |> Date.add(9) |> Date.to_iso8601()

      lv |> form("#invoice-form", Map.put(line(item), "due_date", due)) |> render_change()

      assert has_element?(lv, ~s{#invoice-terms option[value="custom"][selected]})
      assert has_element?(lv, ~s{#invoice-due[value="#{due}"]})
    end

    test "saves the discount, due date, reference and notes", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")

      lv
      |> form(
        "#invoice-form",
        line(item, %{"discount" => "10"})
        |> Map.put("terms", "30")
        |> Map.put("reference_no", "PO-4471")
        |> Map.put("notes", "Thank you")
      )
      |> render_change()

      assert {:error, {:live_redirect, %{to: path}}} =
               lv |> form("#invoice-form") |> render_submit()

      [listed] = Sales.list_invoices()
      invoice = Sales.get_invoice!(listed.id)

      assert Decimal.equal?(invoice.grand_total, Decimal.new("2124.00"))
      assert invoice.due_date == Date.add(Date.utc_today(), 30)
      assert invoice.reference_no == "PO-4471"
      assert invoice.notes == "Thank you"
      assert [%{discount: discount}] = invoice.lines
      assert Decimal.equal?(discount, Decimal.new("10"))

      {:ok, _show, html} = live(conn, path)
      assert html =~ "PO-4471"
      assert html =~ "Discount given"
      assert html =~ "Thank you"
      assert html =~ "Rupees Two Thousand One Hundred Twenty-Four Only"
    end

    test "names the line that is wrong", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")
      lv |> form("#invoice-form", line(item, %{"qty" => "0"})) |> render_change()

      html = lv |> form("#invoice-form") |> render_submit()

      assert html =~ "Line 1: Qty must be greater than 0"
    end
  end
end
