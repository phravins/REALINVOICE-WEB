defmodule RealinvoiceCloud.CompanyTest do
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Sales

  defp save_profile(attrs \\ %{}) do
    {:ok, profile} =
      Company.update_profile(
        owner_scope(),
        Enum.into(attrs, %{
          legal_name: "Vaanavil Systems",
          state: "Tamil Nadu",
          gstin: "33AABCV1234M1ZG"
        })
      )

    profile
  end

  describe "profile" do
    test "fills PAN from the GSTIN and refuses a GSTIN from another state" do
      profile = save_profile()
      assert profile.pan == "AABCV1234M"

      assert {:error, cs} = Company.update_profile(owner_scope(), %{state: "Kerala"})
      assert %{state: ["does not match the GSTIN's state code"]} = errors_on(cs)
    end

    test "is printed as the supplier and decides the home state" do
      save_profile(%{state: "Karnataka", gstin: "29AAGCB7383J1Z4", pan: nil})
      assert Company.issuer().gstin == "29AAGCB7383J1Z4"
      assert Company.home_state() == "Karnataka"
    end

    test "only the owner may change it" do
      assert {:error, :forbidden} =
               Company.update_profile(scope_fixture("accountant"), %{legal_name: "X"})
    end
  end

  describe "numbering" do
    test "a custom series is used for the next office invoice" do
      series = Company.number_series("sales_invoice")

      {:ok, _} =
        Company.update_number_series(owner_scope(), series, %{
          prefix: "VS-",
          include_fy: false,
          padding: 5
        })

      assert Sales.next_invoice_no(Sales.cloud_desk()) == "VS-00001"
    end

    test "a tax invoice number may not exceed 16 characters" do
      series = Company.number_series("sales_invoice")

      assert {:error, cs} =
               Company.update_number_series(owner_scope(), series, %{
                 prefix: "ABCDEFGH",
                 padding: 6
               })

      assert %{prefix: [_]} = errors_on(cs)
    end
  end

  describe "period locking" do
    setup do
      save_profile()
      item = item_fixture(%{store_node_id: Sales.cloud_desk(), hsn_sac: "8517"})
      %{item: item}
    end

    test "no office invoice can be raised, edited or cancelled on a locked date", %{item: item} do
      last_month = Date.add(Date.utc_today(), -40)
      {:ok, invoice} = raise_on(item, last_month)

      {:ok, _} = Company.lock_books_until(owner_scope(), Date.add(Date.utc_today(), -30))

      assert {:error, :period_locked} = raise_on(item, last_month)

      assert {:error, :period_locked} =
               Sales.update_invoice(owner_scope(), invoice, %{notes: "late"})

      assert {:error, :period_locked} = Sales.cancel_invoice(owner_scope(), invoice, "late")
      assert {:ok, _} = raise_on(item, Date.utc_today())
    end

    test "a closed financial year locks every date in it", %{item: item} do
      year = Company.ensure_financial_year(Date.utc_today())
      {:ok, _} = Company.close_financial_year(owner_scope(), year)

      assert {:error, :period_locked} = raise_on(item, Date.utc_today())

      assert {:error, :forbidden} =
               Company.reopen_financial_year(scope_fixture("accountant"), year)
    end

    test "a desk invoice still syncs into a locked period, flagged" do
      {:ok, _} = Company.lock_books_until(owner_scope(), Date.utc_today())
      invoice = invoice_fixture()
      assert invoice.posted_after_lock
    end
  end

  test "office writes are audited with who, what and the change" do
    scope = owner_scope()
    {:ok, customer} = Sales.create_customer(scope, %{name: "Audited Traders"})
    {:ok, _} = Sales.update_customer(scope, customer, %{"mobile" => "+91 90000 00000"})

    assert [update, create] = Audit.list_events(%{action: "customer."})
    assert create.actor_label == scope.user.email
    assert update.changes["mobile"] == [nil, "+91 90000 00000"]
  end

  defp raise_on(item, date) do
    Sales.create_manual_invoice(owner_scope(), %{
      date: date,
      payment_type: "Cash",
      lines: [%{item_id: item.id, qty: "1", rate: "100", tax_rate: "18"}]
    })
  end
end
