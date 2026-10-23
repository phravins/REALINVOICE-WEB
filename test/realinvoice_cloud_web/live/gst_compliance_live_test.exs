defmodule RealinvoiceCloudWeb.GstComplianceLiveTest do
  @moduledoc """
  The GST reports page and its CSV, and the Rule 46 particulars on a printed
  tax invoice.
  """
  use RealinvoiceCloudWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Catalogue

  setup %{conn: conn} do
    %{conn: log_in_user(conn, user_fixture())}
  end

  describe "GST reports" do
    setup do
      customer = customer_fixture()
      item = item_fixture(%{hsn_sac: "8517"})
      invoice = invoice_fixture(%{customer_id: customer.id, lines: line(item)})
      %{invoice: invoice}
    end

    test "opens on the summary and moves between GSTR-1 tables", %{conn: conn, invoice: invoice} do
      {:ok, lv, _html} = live(conn, ~p"/gst/gstr1")

      assert has_element?(lv, "#section-summary[data-active=true]")
      assert has_element?(lv, "#report-table-summary")

      lv |> element("#section-b2b") |> render_click()
      assert has_element?(lv, "#report-table-b2b", invoice.invoice_no)
      assert has_element?(lv, "#report-table-b2b", "33AABCV1234M1ZG")

      lv |> element("#section-hsn") |> render_click()
      assert has_element?(lv, "#report-table-hsn", "8517")
    end

    test "the period filter narrows the report", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/gst/gstr1")

      lv
      |> form("#report-filters", %{"from" => "2020-01-01", "to" => "2020-01-31"})
      |> render_change()

      assert_patch(lv)
      refute has_element?(lv, "#report-table-summary")
    end

    test "exports a section as CSV", %{conn: conn, invoice: invoice} do
      today = Date.to_iso8601(Date.utc_today())
      conn = get(conn, ~p"/gst/gstr1.csv?#{[section: "b2b", from: today, to: today]}")

      assert response_content_type(conn, :csv)
      assert get_resp_header(conn, "content-disposition") |> hd() =~ "gstr1-b2b-all-desks"
      assert response(conn, 200) =~ invoice.invoice_no
    end

    test "is for signed-in staff only" do
      assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/gst/gstr1")
      assert build_conn() |> get(~p"/gst/gstr1.csv") |> redirected_to() == "/users/log-in"
    end
  end

  describe "the printed tax invoice" do
    test "carries the Rule 46 particulars", %{conn: conn} do
      customer = customer_fixture(%{address: "12 Anna Salai\nChennai 600002"})

      item =
        Catalogue.create_item(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          item_code: "SW",
          rate: "100.05",
          tax_rate: "18",
          hsn_sac: "85176290"
        })

      {:ok, item} = item

      {:ok, invoice} =
        Sales.create_manual_invoice(RealinvoiceCloud.AccountsFixtures.owner_scope(), %{
          customer_id: customer.id,
          payment_type: "Cash",
          reverse_charge: true,
          lines: [%{item_id: item.id, qty: "1", rate: "100.05", tax_rate: "18"}]
        })

      # The HSN is copied onto the line when billed.
      assert [%{hsn_sac: "85176290"}] = invoice.lines

      html = conn |> get(~p"/invoices/#{invoice}/print") |> html_response(200)

      assert html =~ "TAX INVOICE"
      assert html =~ "Original for recipient"
      assert html =~ "85176290"
      assert html =~ "HSN/SAC-wise tax summary"
      assert html =~ "Tamil Nadu (33)"
      assert html =~ "12 Anna Salai"
      assert html =~ "Round off"
      assert html =~ "Authorised signatory"
      assert html =~ "payable by the recipient under reverse charge"

      duplicate = conn |> get(~p"/invoices/#{invoice}/print?copy=duplicate") |> html_response(200)
      assert duplicate =~ "Duplicate for transporter"
    end

    test "is a bill of supply when nothing on it is taxed", %{conn: conn} do
      item = item_fixture(%{tax_rate: "0"})

      invoice =
        invoice_fixture(%{
          lines: [%{item_id: item.id, qty: "1", rate: "10", tax_rate: "0", line_total: "10"}],
          cgst: "0.00",
          sgst: "0.00",
          grand_total: "10.00"
        })

      {:ok, lv, _html} = live(conn, ~p"/invoices/#{invoice}")
      assert has_element?(lv, "#invoice-title", "BILL OF SUPPLY")
    end
  end

  describe "the customer book" do
    test "refuses a GSTIN whose check digit is wrong", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/customers/new")

      html =
        lv
        |> form("#customer-form", %{
          "customer" => %{"name" => "Karpagam", "gstin" => "33AABCV1234M1Z7"}
        })
        |> render_submit()

      assert html =~ "check digit that does not match"
      assert Sales.list_customers() == []
    end
  end

  defp line(item) do
    [%{item_id: item.id, qty: "1", rate: item.rate, tax_rate: "18", line_total: item.rate}]
  end
end
