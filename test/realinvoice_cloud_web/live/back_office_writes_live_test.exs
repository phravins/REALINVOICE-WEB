defmodule RealinvoiceCloudWeb.BackOfficeWritesLiveTest do
  @moduledoc """
  Raising an invoice and keeping a customer book from the back office.
  """
  use RealinvoiceCloudWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Sales

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture())}
  end

  describe "getting to the forms" do
    test "the invoice list offers a new invoice", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/invoices")

      assert html =~ "New invoice"
      assert lv |> element(~s{a[href="/invoices/new"]}) |> has_element?()
    end

    test "the customer list offers a new customer", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/customers")

      assert html =~ "New customer"
      assert lv |> element(~s{a[href="/customers/new"]}) |> has_element?()
    end
  end

  describe "raising an invoice" do
    setup do
      %{
        item:
          item_fixture(%{description: "24-port PoE Switch", rate: "1000.00", tax_rate: "18.00"})
      }
    end

    defp line_params(item, overrides \\ %{}) do
      line = Enum.into(overrides, %{"item_id" => to_string(item.id), "qty" => "2"})
      %{"lines" => %{"0" => line}}
    end

    test "prices a line as soon as an item is chosen", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")

      html = lv |> form("#invoice-form", line_params(item)) |> render_change()

      # Rate and tax come from the catalogue, and the line totals up.
      assert html =~ "1000.00"
      assert html =~ "₹2,000.00"
      # Counter sale in the home state: CGST + SGST, not IGST.
      assert html =~ "CGST"
      assert html =~ "₹2,360.00"
    end

    test "cannot be saved with nothing on it", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/invoices/new")

      assert html =~ "Choose an item on at least one line"
      assert lv |> element("#save-invoice[disabled]") |> has_element?()
    end

    test "saves, numbers itself and lands on the invoice", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")

      lv |> form("#invoice-form", line_params(item)) |> render_change()

      assert {:error, {:live_redirect, %{to: path}}} =
               lv |> form("#invoice-form") |> render_submit()

      assert [invoice] = Sales.list_invoices()
      assert path == "/invoices/#{invoice.id}"

      assert invoice.invoice_no ==
               "RI/#{RealinvoiceCloud.Company.FinancialYear.label(Date.utc_today())}/0001"

      assert invoice.store_node_id == "CLOUD"
      assert Decimal.equal?(invoice.grand_total, Decimal.new("2360.00"))

      {:ok, _show, html} = live(conn, path)
      assert html =~ "RI/#{RealinvoiceCloud.Company.FinancialYear.label(Date.utc_today())}/0001"
      assert html =~ "24-port PoE Switch"
    end

    test "records the signed-in user as who raised it", %{conn: conn, item: item} do
      user = user_fixture()
      conn = log_in_user(conn, user)

      {:ok, lv, _html} = live(conn, ~p"/invoices/new")
      lv |> form("#invoice-form", line_params(item)) |> render_change()
      lv |> form("#invoice-form") |> render_submit()

      assert [invoice] = Sales.list_invoices()
      assert invoice.created_by == user.email
    end

    test "charges IGST for an out-of-state customer", %{conn: conn, item: item} do
      customer = customer_fixture(%{name: "Nandhini Traders", place_of_supply: "Karnataka"})

      {:ok, lv, _html} = live(conn, ~p"/invoices/new")

      html =
        lv
        |> form(
          "#invoice-form",
          Map.merge(line_params(item), %{"customer_id" => to_string(customer.id)})
        )
        |> render_change()

      assert html =~ "IGST"
      refute html =~ ">CGST<"

      lv |> form("#invoice-form") |> render_submit()

      assert [invoice] = Sales.list_invoices()
      assert Decimal.equal?(invoice.igst, Decimal.new("360.00"))
      assert invoice.customer_id == customer.id
    end

    test "keeps an edited rate rather than the catalogue's", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")

      lv |> form("#invoice-form", line_params(item)) |> render_change()

      html =
        lv
        |> form("#invoice-form", line_params(item, %{"qty" => "1", "rate" => "850.00"}))
        |> render_change()

      assert html =~ "₹850.00"

      lv |> form("#invoice-form") |> render_submit()

      assert [listed] = Sales.list_invoices()
      assert [line] = Sales.get_invoice!(listed.id).lines
      assert Decimal.equal?(line.rate, Decimal.new("850.00"))
    end

    test "lines can be added and removed", %{conn: conn, item: item} do
      {:ok, lv, _html} = live(conn, ~p"/invoices/new")

      lv |> form("#invoice-form", line_params(item)) |> render_change()
      html = lv |> element("#add-line") |> render_click()

      assert html =~ "Choose an item"

      # The filled row survives the new one being added.
      assert lv |> element("#invoice-form") |> render() =~ "₹2,000.00"

      # Removing rows leaves the form usable rather than empty.
      lv |> element(~s{tbody tr:first-child button[phx-click="remove_line"]}) |> render_click()

      html =
        lv |> element(~s{tbody tr:first-child button[phx-click="remove_line"]}) |> render_click()

      assert html =~ "Choose an item"
      refute html =~ "₹2,000.00"
    end

    test "tells the user when there is nothing to bill", %{conn: conn} do
      Sales.delete_all_billing_data!()

      {:ok, _lv, html} = live(conn, ~p"/invoices/new")

      assert html =~ "No items to bill"
      refute html =~ "invoice-form"
    end

    test "the new invoice appears on an open invoice list", %{conn: conn, item: item} do
      {:ok, list, _html} = live(conn, ~p"/invoices")
      {:ok, form_lv, _html} = live(conn, ~p"/invoices/new")

      form_lv |> form("#invoice-form", line_params(item)) |> render_change()
      form_lv |> form("#invoice-form") |> render_submit()

      html = render(list)
      assert html =~ "RI/#{RealinvoiceCloud.Company.FinancialYear.label(Date.utc_today())}/0001"
      assert html =~ "CLOUD"
    end
  end

  describe "the customer book" do
    test "records a new customer and shows their page", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      params = %{
        "customer" => %{
          "name" => "Karpagam Traders",
          "gstin" => "33AABCV1234M1ZG",
          "place_of_supply" => "Tamil Nadu",
          "mobile" => "+91 98400 11223"
        }
      }

      assert {:error, {:live_redirect, %{to: path}}} =
               lv |> form("#customer-form", params) |> render_submit()

      assert [customer] = Sales.list_customers()
      assert path == "/customers/#{customer.id}"
      assert customer.store_node_id == "CLOUD"

      {:ok, _show, html} = live(conn, path)
      assert html =~ "Karpagam Traders"
      assert html =~ "33AABCV1234M1ZG"
      assert html =~ "Nothing billed yet"
    end

    test "reports a bad GSTIN instead of saving it", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      html =
        lv
        |> form("#customer-form", %{"customer" => %{"name" => "Karpagam", "gstin" => "NOPE"}})
        |> render_submit()

      assert html =~ "is not a valid GSTIN"
      assert Sales.list_customers() == []
    end

    test "requires a name", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      html = lv |> form("#customer-form", %{"customer" => %{"name" => ""}}) |> render_submit()

      assert html =~ "can&#39;t be blank"
    end

    test "a customer's page lists what they have been billed", %{conn: conn} do
      customer = customer_fixture(%{name: "Vaanavil Systems"})
      invoice = invoice_fixture(%{customer_id: customer.id, invoice_no: "RI-2026-0042"})
      credit_note_fixture(%{original_invoice_id: invoice.id, grand_total: "100.00"})
      invoice_fixture(%{invoice_no: "RI-2026-9999"})

      {:ok, _lv, html} = live(conn, ~p"/customers/#{customer}")

      assert html =~ "RI-2026-0042"
      refute html =~ "RI-2026-9999"
      assert html =~ "less ₹100.00 credited"
    end

    test "corrects a customer the office owns", %{conn: conn} do
      {:ok, customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          name: "Karpagam Traders"
        })

      {:ok, lv, html} = live(conn, ~p"/customers/#{customer}/edit")
      refute html =~ "belongs to"

      lv
      |> form("#customer-form", %{"customer" => %{"name" => "Karpagam Traders Pvt Ltd"}})
      |> render_submit()

      assert Sales.get_customer!(customer.id).name == "Karpagam Traders Pvt Ltd"
    end

    test "warns before correcting a record a desk owns", %{conn: conn} do
      customer = customer_fixture(%{store_node_id: "POS-01"})

      {:ok, _lv, html} = live(conn, ~p"/customers/#{customer}/edit")

      assert html =~ "This record belongs to POS-01"
      assert html =~ "whichever edit is later wins"
    end

    test "a customer can be reached from the list", %{conn: conn} do
      customer = customer_fixture(%{name: "Vaanavil Systems"})

      {:ok, lv, _html} = live(conn, ~p"/customers")

      assert lv |> element(~s{a[href="/customers/#{customer.id}"]}) |> has_element?()
    end

    test "a new customer can be billed straight away", %{conn: conn} do
      item = item_fixture()

      {:ok, customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          name: "Karpagam Traders"
        })

      {:ok, lv, html} = live(conn, ~p"/invoices/new")

      assert html =~ "Karpagam Traders"

      lv
      |> form("#invoice-form", %{
        "customer_id" => to_string(customer.id),
        "lines" => %{"0" => %{"item_id" => to_string(item.id), "qty" => "1"}}
      })
      |> render_change()

      lv |> form("#invoice-form") |> render_submit()

      assert [invoice] = Sales.list_invoices()
      assert invoice.customer_id == customer.id
    end
  end
end
