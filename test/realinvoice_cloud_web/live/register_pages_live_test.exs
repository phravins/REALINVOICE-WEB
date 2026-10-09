defmodule RealinvoiceCloudWeb.RegisterPagesLiveTest do
  @moduledoc """
  The V1 register screens: each renders, each is gated by role, and the main
  entry flows (purchase bill, vendor payment, customer receipt) work end to end.
  """
  use RealinvoiceCloudWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Sales.Receipts

  @owner_pages ~w(/bills /bills/new /payments /payments/new /vendors /vendors/new /categories
                  /receipts /receipts/new /reports /reports?tab=payables /reports?tab=exports /gst
                  /settings/company /settings/numbering /settings/periods /settings/users
                  /settings/audit /settings/backup)

  test "every register page renders for the owner", %{conn: conn} do
    conn = log_in_user(conn, user_fixture())

    for path <- @owner_pages do
      assert {:ok, _lv, html} = live(conn, path), path
      assert html =~ "<main" or html =~ "phx-main" or html =~ "Settings" or html =~ "id=", path
    end
  end

  test "billing staff cannot open purchases, settings or exports", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(%{role: "billing"}))

    for path <-
          ~w(/bills /vendors /payments /settings/company /settings/users /settings/audit /reports) do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, path), path
    end

    assert {:ok, _lv, html} = live(conn, ~p"/receipts")
    refute html =~ ~s(href="/bills")
  end

  test "receipts and vendor payments say which way the money moves", %{conn: conn} do
    conn = log_in_user(conn, user_fixture())

    {:ok, receipts, _html} = live(conn, ~p"/receipts")
    assert has_element?(receipts, ~s{#receipts-intro a[href="/payments"]})

    {:ok, payments, _html} = live(conn, ~p"/payments")
    assert has_element?(payments, ~s{#payments-intro a[href="/receipts"]})
  end

  test "purchase staff cannot open sales", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(%{role: "purchase"}))
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/invoices")
    assert {:ok, _lv, _html} = live(conn, ~p"/bills")
  end

  test "an accountant reads and exports but sees no write buttons", %{conn: conn} do
    bill_fixture()
    conn = log_in_user(conn, user_fixture(%{role: "accountant"}))

    {:ok, _lv, html} = live(conn, ~p"/bills")
    refute html =~ ~s(href="/bills/new")
    assert {:error, {:redirect, _}} = live(conn, ~p"/bills/new")

    {:ok, lv, _html} = live(conn, ~p"/reports?tab=exports")
    assert has_element?(lv, "#export-all")
    assert get(conn, ~p"/exports/sales").status == 200
    assert get(conn, ~p"/exports/backup.zip").status == 403
  end

  test "recording a purchase bill through the form", %{conn: conn} do
    vendor = vendor_fixture()
    category = category_fixture()
    conn = log_in_user(conn, user_fixture())
    {:ok, lv, _html} = live(conn, ~p"/bills/new")

    params = %{
      "vendor_id" => vendor.id,
      "bill_no" => "TN/2026/88",
      "bill_date" => Date.to_iso8601(Date.utc_today()),
      "lines" => %{
        "0" => %{
          "category_id" => category.id,
          "description" => "Cartons",
          "qty" => "10",
          "rate" => "50"
        }
      }
    }

    lv |> form("#bill-form", params) |> render_change()
    assert lv |> element("#bill-total") |> render() =~ "₹590.00"

    lv |> form("#bill-form", params) |> render_submit()
    assert [bill] = Purchases.list_bills()
    assert_redirect(lv, ~p"/bills/#{bill}")
    assert bill.bill_no == "TN/2026/88"
  end

  test "recording a customer receipt settles the chosen invoice", %{conn: conn} do
    customer = customer_fixture()
    invoice = invoice_fixture(%{customer_id: customer.id, payment_type: "Credit"})
    conn = log_in_user(conn, user_fixture())
    {:ok, lv, _html} = live(conn, ~p"/receipts/new")

    lv |> form("#receipt-form", %{"customer_id" => customer.id}) |> render_change()
    assert has_element?(lv, "#receipt-form-open")

    lv
    |> form("#receipt-form", %{
      "customer_id" => customer.id,
      "amount" => Decimal.to_string(invoice.grand_total),
      "allocations" => %{to_string(invoice.id) => Decimal.to_string(invoice.grand_total)}
    })
    |> render_submit()

    assert_redirect(lv, ~p"/receipts")

    assert Decimal.equal?(
             Receipts.outstanding(RealinvoiceCloud.Sales.get_invoice!(invoice.id)),
             0
           )
  end

  test "a receipt prints as a voucher for roles that see sales", %{conn: conn} do
    customer = customer_fixture()

    {:ok, receipt} =
      Receipts.create_receipt(owner_scope(), %{
        customer_id: customer.id,
        date: Date.utc_today(),
        mode: "UPI",
        amount: "500"
      })

    html =
      conn
      |> log_in_user(user_fixture())
      |> get(~p"/receipts/#{receipt}/print")
      |> html_response(200)

    assert html =~ "RECEIPT VOUCHER"
    assert html =~ receipt.number

    purchase = log_in_user(build_conn(), user_fixture(%{role: "purchase"}))
    assert get(purchase, ~p"/receipts/#{receipt}/print").status == 403
  end

  test "the dashboard answers the five questions", %{conn: conn} do
    invoice_fixture(%{date: Date.utc_today()})
    bill_fixture()
    conn = log_in_user(conn, user_fixture())
    {:ok, lv, _html} = live(conn, ~p"/")

    for id <- ~w(q-billed q-received q-pending q-to-pay q-gst-sales q-gst-purchases q-gst-payable) do
      assert has_element?(lv, "##{id}")
    end
  end

  test "the owner adds a person with a role", %{conn: conn} do
    conn = log_in_user(conn, user_fixture())
    {:ok, lv, _html} = live(conn, ~p"/settings/users")

    lv
    |> form("#new-user-form", %{
      "user" => %{
        "email" => "accounts@example.com",
        "password" => "a long first password",
        "role" => "accountant"
      }
    })
    |> render_submit()

    assert has_element?(lv, "#users", "accounts@example.com")
  end
end
