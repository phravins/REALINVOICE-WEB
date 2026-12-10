defmodule RealinvoiceCloudWeb.CustomerDuplicatesLiveTest do
  use RealinvoiceCloudWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales.{Customer, Invoice}

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture(%{role: "owner"}))}
  end

  test "the customer list points to possible duplicates only when there are some", %{conn: conn} do
    customer_fixture(%{name: "Alone", mobile: "9000000001"})
    {:ok, lv, _} = live(conn, ~p"/customers")
    refute has_element?(lv, "#duplicates-link")

    customer_fixture(%{name: "Twin", mobile: "9000000001"})
    {:ok, lv, _} = live(conn, ~p"/customers")
    assert has_element?(lv, "#duplicates-link")
  end

  test "keeping one record merges the others into it", %{conn: conn} do
    keep = customer_fixture(%{name: "Keep Me", mobile: "9840077777"})
    other = customer_fixture(%{name: "Merge Me", mobile: "+91 98400 77777"})
    invoice = invoice_fixture(%{customer_id: other.id})

    {:ok, lv, _} = live(conn, ~p"/customers/duplicates")
    assert has_element?(lv, "#duplicate-#{other.id}")

    lv |> element("#keep-#{keep.id}") |> render_click()

    refute has_element?(lv, "#duplicate-groups")
    refute Repo.get(Customer, other.id)
    assert Repo.get!(Invoice, invoice.id).customer_id == keep.id
  end

  test "with nothing to merge the page says so", %{conn: conn} do
    {:ok, lv, html} = live(conn, ~p"/customers/duplicates")
    refute has_element?(lv, "#duplicate-groups")
    assert html =~ "No possible duplicates"
  end
end
