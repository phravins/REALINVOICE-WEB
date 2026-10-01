defmodule RealinvoiceCloudWeb.RowActionsLiveTest do
  use RealinvoiceCloudWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Billing

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture())}
  end

  test "all three lists expose only icons with accessible edit and delete labels", %{conn: conn} do
    customer = customer_fixture()
    item = item_fixture()
    invoice = invoice_fixture()

    for {path, prefix, record} <- [
          {~p"/customers", "customer", customer},
          {~p"/items", "item", item},
          {~p"/invoices", "invoice", invoice}
        ] do
      {:ok, view, _} = live(conn, path)
      row = "##{prefix}-#{record.id}"
      assert has_element?(view, "#{row} a[href='#{path}/#{record.id}/edit'][aria-label]")
      assert has_element?(view, "#{row} .hero-pencil-square")

      assert has_element?(
               view,
               "#{row} button[phx-click='delete'][data-confirm][aria-label] .hero-trash"
             )

      refute has_element?(view, "#{row}[phx-click]")
    end
  end

  test "pencil links reach the existing customer and item edit forms", %{conn: conn} do
    for {path, record, selector} <- [
          {~p"/customers", customer_fixture(), "#customer-form"},
          {~p"/items", item_fixture(), "#item-form"}
        ] do
      {:ok, view, _} = live(conn, path)

      {:ok, edit, _} =
        view
        |> element("a[href='#{path}/#{record.id}/edit'][aria-label]")
        |> render_click()
        |> follow_redirect(conn)

      assert has_element?(edit, selector)
    end
  end

  test "bin deletes unused catalogue rows and updates filtered counts", %{conn: conn} do
    customer = customer_fixture(%{name: "Delete Customer"})
    item = item_fixture(%{item_code: "DELETE-ITEM"})

    for {path, prefix, record, query} <- [
          {"/customers", "customer", customer, "Delete"},
          {"/items", "item", item, "DELETE"}
        ] do
      {:ok, view, _} = live(conn, "#{path}?q=#{query}")
      view |> element("##{prefix}-#{record.id} button[phx-click='delete']") |> render_click()
      refute has_element?(view, "##{prefix}-#{record.id}")
      assert render(view) =~ "No matching"
    end
  end

  test "deleting an invoice updates all open invoice lists", %{conn: conn} do
    invoice = invoice_fixture()
    {:ok, view, _} = live(conn, ~p"/invoices")
    {:ok, other, _} = live(conn, ~p"/invoices")
    view |> element("#invoice-#{invoice.id} button[phx-click='delete']") |> render_click()
    refute has_element?(view, "#invoice-#{invoice.id}")
    refute has_element?(other, "#invoice-#{invoice.id}")
    assert render(view) =~ "No invoices yet"
  end

  test "blocked deletes show useful errors and keep the rows", %{conn: conn} do
    customer = customer_fixture()
    invoice = invoice_fixture(%{customer_id: customer.id})
    item = hd(invoice.lines).item
    credit_note_fixture(%{original_invoice_id: invoice.id})

    for {path, prefix, record} <- [
          {~p"/customers", "customer", customer},
          {~p"/items", "item", item},
          {~p"/invoices", "invoice", invoice}
        ] do
      {:ok, view, _} = live(conn, path)

      html =
        view |> element("##{prefix}-#{record.id} button[phx-click='delete']") |> render_click()

      assert html =~ "cannot be deleted"
      assert has_element?(view, "##{prefix}-#{record.id}")
    end
  end

  test "desk invoice edit saves headers while preserving original charges", %{conn: conn} do
    invoice = invoice_fixture(%{payment_type: "Card"})
    {:ok, view, _} = live(conn, ~p"/invoices")

    {:ok, edit, _} =
      view
      |> element("a[href='/invoices/#{invoice.id}/edit']")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(edit, "#invoice-edit-notice")
    assert has_element?(edit, "input[name='lines[0][qty]'][disabled]")

    edit
    |> form("#invoice-form", %{"payment_type" => "UPI", "notes" => "Edited invoice"})
    |> render_submit()

    assert_redirect(edit, ~p"/invoices/#{invoice}")
    saved = Billing.get_invoice!(invoice.id)
    assert saved.payment_type == "UPI"
    assert saved.notes == "Edited invoice"
    assert saved.lines == invoice.lines
    assert Decimal.equal?(saved.grand_total, invoice.grand_total)
  end

  test "office invoice edit changes lines and refreshes an open filtered list", %{conn: conn} do
    item = item_fixture(%{rate: "100", tax_rate: "18"})

    {:ok, invoice} =
      Billing.create_manual_invoice(%{
        payment_type: "Cash",
        lines: [%{item_id: item.id, qty: "1", rate: "100", tax_rate: "18"}]
      })

    {:ok, list, _} = live(conn, ~p"/invoices?from=2026-10-01")
    {:ok, edit, _} = live(conn, ~p"/invoices/#{invoice}/edit")
    refute has_element?(edit, "#invoice-edit-notice")

    edit
    |> form("#invoice-form", %{"date" => "2026-09-01", "lines" => %{"0" => %{"qty" => "3"}}})
    |> render_submit()

    assert_redirect(edit, ~p"/invoices/#{invoice}")
    saved = Billing.get_invoice!(invoice.id)
    assert Decimal.equal?(saved.grand_total, Decimal.new("354"))
    refute has_element?(list, "#invoice-#{invoice.id}")
  end

  test "invoice edit requires authentication", %{conn: _conn} do
    invoice = invoice_fixture()

    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/invoices/#{invoice}/edit")
  end

  test "deleting a row already removed in another session does not crash", %{conn: conn} do
    for {path, prefix, record, delete} <- [
          {~p"/customers", "customer", customer_fixture(), &Billing.delete_customer/1},
          {~p"/items", "item", item_fixture(), &Billing.delete_item/1}
        ] do
      {:ok, view, _} = live(conn, path)
      assert {:ok, _} = delete.(record)

      html =
        view |> element("##{prefix}-#{record.id} button[phx-click='delete']") |> render_click()

      assert html =~ "already deleted"
      refute has_element?(view, "##{prefix}-#{record.id}")
    end
  end
end
