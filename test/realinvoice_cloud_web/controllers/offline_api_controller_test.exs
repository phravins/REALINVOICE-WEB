defmodule RealinvoiceCloudWeb.OfflineApiControllerTest do
  @moduledoc """
  The offline app's API: what a signed-in browser may hold, and how the writes
  it queued without a network are replayed through the office's own rules.
  """
  use RealinvoiceCloudWeb.ConnCase, async: true

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.{Audit, Company, Repo}
  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Sales.{Customer, Invoice, Receipt}

  defp signed_in(role) do
    user = user_fixture(%{role: role})
    conn = build_conn() |> log_in_user(user) |> put_req_header("accept", "application/json")
    # A real browser takes its token from /session; the test does the same.
    %{"csrf_token" => token} = conn |> get(~p"/app/offline/session") |> json_response(200)
    {conn |> recycle() |> log_in_user(user) |> put_req_header("x-csrf-token", token), user}
  end

  defp send_ops(conn, ops) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/app/offline/push", %{"ops" => ops})
    |> json_response(200)
    |> Map.fetch!("results")
  end

  defp op(kind, payload, extra \\ %{}) do
    Map.merge(%{"op_id" => Ecto.UUID.generate(), "kind" => kind, "payload" => payload}, extra)
  end

  defp office_item do
    item_fixture(%{store_node_id: "CLOUD", hsn_sac: "8544", rate: "100.00", tax_rate: "18.00"})
  end

  describe "session" do
    test "says who is signed in and what they may do, with a CSRF token" do
      {conn, user} = signed_in("billing")
      body = conn |> get(~p"/app/offline/session") |> json_response(200)

      assert body["user"]["email"] == user.email
      assert "manage_sales" in body["user"]["can"]
      refute "cancel_invoice" in body["user"]["can"]
      assert is_binary(body["csrf_token"])
      assert body["company"]["home_state"]
    end

    test "is a 401 in JSON when signed out, never a redirect" do
      conn = build_conn() |> put_req_header("accept", "application/json")

      assert conn |> get(~p"/app/offline/session") |> json_response(401) == %{
               "error" => "signed_out"
             }

      assert build_conn() |> get(~p"/app/offline/snapshot") |> response(401)
    end

    test "is not cached by anyone between here and the browser" do
      {conn, _} = signed_in("billing")
      conn = get(conn, ~p"/app/offline/snapshot")
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end
  end

  describe "snapshot" do
    test "billing staff get customers, items, invoices and receipts" do
      customer = customer_fixture(%{name: "Vaanavil Systems"})
      invoice = invoice_fixture(%{customer_id: customer.id})
      {conn, _} = signed_in("billing")

      snap = conn |> get(~p"/app/offline/snapshot") |> json_response(200)
      assert Enum.any?(snap["customers"], &(&1["name"] == "Vaanavil Systems"))
      assert Enum.any?(snap["items"])
      assert [%{"invoice_no" => no, "lines" => [_ | _]} | _] = snap["invoices"]
      assert no == invoice.invoice_no
      assert snap["receipts"] == []
      assert snap["full"]
    end

    test "purchase staff get the catalogue only — no customers, invoices or receipts" do
      customer_fixture()
      invoice_fixture()
      {conn, _} = signed_in("purchase")

      snap = conn |> get(~p"/app/offline/snapshot") |> json_response(200)
      assert Map.has_key?(snap, "items")
      refute Map.has_key?(snap, "customers")
      refute Map.has_key?(snap, "invoices")
      refute Map.has_key?(snap, "receipts")
    end

    test "a later snapshot carries only what changed, and deletions" do
      old = customer_fixture(%{name: "Old Customer"})
      {conn, user} = signed_in("owner")
      first = conn |> get(~p"/app/offline/snapshot") |> json_response(200)

      # Back-date the old row so the overlap window cannot catch it.
      Repo.update_all(Customer, set: [updated_at: ~U[2026-01-01 00:00:00Z]])
      new = customer_fixture(%{name: "New Customer"})

      {:ok, _} =
        RealinvoiceCloud.Sales.delete_customer(
          RealinvoiceCloud.Accounts.Scope.for_user(user),
          old
        )

      later =
        conn
        |> recycle()
        |> log_in_user(user)
        |> get(~p"/app/offline/snapshot?since=#{first["next_since"]}")
        |> json_response(200)

      refute later["full"]
      assert Enum.map(later["customers"], & &1["name"]) == [new.name]
      assert old.uid in later["deleted"]["customers"]
    end
  end

  describe "push" do
    test "an offline customer and an invoice to them are saved in order, numbered and audited" do
      item = office_item()
      {conn, user} = signed_in("billing")

      customer_op =
        op("customer.create", %{
          "name" => "Offline Traders",
          "mobile" => "9840011111",
          "place_of_supply" => "Karnataka"
        })

      invoice_op =
        op("invoice.create", %{
          "customer_ref" => customer_op["op_id"],
          "date" => Date.to_iso8601(Date.utc_today()),
          "payment_type" => "Credit",
          "lines" => [%{"item_id" => item.id, "qty" => "2"}]
        })

      [c, i] = send_ops(conn, [customer_op, invoice_op])
      assert c["status"] == "applied"
      assert i["status"] == "applied"

      invoice = Repo.get!(Invoice, i["record"]["id"]) |> Repo.preload(:customer)
      assert invoice.customer.name == "Offline Traders"
      assert invoice.invoice_no =~ "/"
      assert invoice.store_node_id == "CLOUD"
      assert invoice.created_by == user.email
      # Priced by the server from the item: 2 × 100 at 18%.
      assert Decimal.equal?(invoice.subtotal, Decimal.new("200.00"))
      tax = invoice.cgst |> Decimal.add(invoice.sgst) |> Decimal.add(invoice.igst)
      assert Decimal.equal?(tax, Decimal.new("36.00"))
      assert i["record"]["invoice_no"] == invoice.invoice_no

      assert Enum.any?(Audit.list_events(%{}), &(&1.action == "invoice.create"))
    end

    test "a replayed operation writes nothing twice" do
      {conn, user} = signed_in("billing")
      create = op("customer.create", %{"name" => "Once Only", "mobile" => "9840022222"})

      [first] = send_ops(conn, [create])

      [again] =
        send_ops(
          conn
          |> recycle()
          |> log_in_user(user)
          |> put_req_header("x-csrf-token", get_req_header(conn, "x-csrf-token") |> hd()),
          [create]
        )

      assert first["status"] == "applied"
      assert again["status"] == "applied"
      assert again["replayed"]
      assert again["record"]["id"] == first["record"]["id"]
      assert Repo.aggregate(Customer, :count) == 1
    end

    test "a reference resolves only among the same user's operations" do
      {conn_a, _} = signed_in("billing")
      {conn_b, _} = signed_in("billing")
      create = op("customer.create", %{"name" => "Belongs To A", "mobile" => "9840033333"})
      [%{"status" => "applied"}] = send_ops(conn_a, [create])

      [stolen] =
        send_ops(conn_b, [
          op("receipt.create", %{
            "customer_ref" => create["op_id"],
            "date" => Date.to_iso8601(Date.utc_today()),
            "mode" => "Cash",
            "amount" => "100"
          })
        ])

      assert stolen["status"] == "waiting"
      assert Repo.aggregate(Receipt, :count) == 0
    end

    test "an edit made from an old copy is a conflict unless the user insists" do
      customer = customer_fixture(%{store_node_id: "CLOUD", name: "Before"})
      {conn, user} = signed_in("billing")
      stale = DateTime.add(customer.updated_at, -60) |> DateTime.to_iso8601()

      [conflict] =
        send_ops(conn, [
          op("customer.update", %{"id" => customer.id, "name" => "Mine"}, %{
            "base_updated_at" => stale
          })
        ])

      assert conflict["status"] == "conflict"
      assert conflict["server"]["name"] == "Before"
      assert Repo.get!(Customer, customer.id).name == "Before"

      token = get_req_header(conn, "x-csrf-token") |> hd()
      conn = conn |> recycle() |> log_in_user(user) |> put_req_header("x-csrf-token", token)

      [forced] =
        send_ops(conn, [
          op("customer.update", %{"id" => customer.id, "name" => "Mine"}, %{
            "base_updated_at" => stale,
            "force" => true
          })
        ])

      assert forced["status"] == "applied"
      assert Repo.get!(Customer, customer.id).name == "Mine"
    end

    test "an invoice dated in a locked period is refused with a reason" do
      item = office_item()
      owner = owner_scope()

      {:ok, _} =
        Company.update_profile(owner, %{
          legal_name: "Vaanavil Systems",
          state: "Tamil Nadu",
          gstin: "33AABCV1234M1ZG"
        })

      {:ok, _} = Company.lock_books_until(owner, Date.add(Date.utc_today(), -1))
      {conn, _} = signed_in("billing")

      [refused] =
        send_ops(conn, [
          op("invoice.create", %{
            "date" => Date.to_iso8601(Date.add(Date.utc_today(), -5)),
            "payment_type" => "Cash",
            "lines" => [%{"item_id" => item.id, "qty" => "1"}]
          })
        ])

      assert refused["status"] == "rejected"
      assert hd(refused["errors"]["base"]) =~ "locked"
      assert Repo.aggregate(Invoice, :count) == 0
    end

    test "a role is held to what it may do" do
      {conn, _} = signed_in("accountant")

      [refused] =
        send_ops(conn, [
          op("item.create", %{
            "item_code" => "X",
            "rate" => "1",
            "tax_rate" => "18",
            "hsn_sac" => "8544"
          })
        ])

      assert refused["status"] == "rejected"
      assert hd(refused["errors"]["base"]) =~ "role"
      assert Repo.aggregate(Item, :count) == 0
    end

    test "validation errors come back field by field" do
      {conn, _} = signed_in("billing")

      [refused] =
        send_ops(conn, [
          op("item.create", %{"item_code" => "NO-HSN", "rate" => "10", "tax_rate" => "18"})
        ])

      assert refused["status"] == "rejected"
      assert refused["errors"]["hsn_sac"]
    end

    test "without the CSRF token a push is refused" do
      user = user_fixture(%{role: "billing"})

      # Phoenix's test helpers skip CSRF checks unless told not to.
      assert_error_sent 403, fn ->
        build_conn()
        |> log_in_user(user)
        |> put_private(:plug_skip_csrf_protection, false)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/app/offline/push", %{"ops" => []})
      end
    end
  end

  describe "purchases" do
    test "purchase staff get vendors, categories, bills and payments — and no sales" do
      vendor = vendor_fixture(%{name: "Sri Murugan Cables"})
      bill_fixture(%{vendor: vendor})
      customer_fixture()
      {conn, _} = signed_in("purchase")

      snap = conn |> get(~p"/app/offline/snapshot") |> json_response(200)
      assert Enum.any?(snap["vendors"], &(&1["name"] == "Sri Murugan Cables"))
      assert [_ | _] = snap["categories"]
      assert [%{"vendor_name" => "Sri Murugan Cables", "lines" => [_ | _]} | _] = snap["bills"]
      assert snap["vendor_payments"] == []
      refute Map.has_key?(snap, "customers")
      refute Map.has_key?(snap, "invoices")
    end

    test "billing staff get no purchases" do
      bill_fixture()
      {conn, _} = signed_in("billing")
      snap = conn |> get(~p"/app/offline/snapshot") |> json_response(200)
      refute Map.has_key?(snap, "bills")
      refute Map.has_key?(snap, "vendors")
    end

    test "an offline vendor, a bill from them and a payment are saved in order" do
      category = category_fixture()
      {conn, _} = signed_in("purchase")
      vendor_op = op("vendor.create", %{"name" => "Offline Supplies", "state" => "Karnataka"})

      bill_op =
        op("bill.create", %{
          "vendor_ref" => vendor_op["op_id"],
          "bill_no" => "OS-118",
          "bill_date" => Date.to_iso8601(Date.utc_today()),
          "lines" => [
            %{
              "category_id" => category.id,
              "description" => "Cat6 cable",
              "qty" => "2",
              "rate" => "1000",
              "tax_rate" => "18"
            }
          ]
        })

      payment_op =
        op("payment.create", %{
          "vendor_ref" => vendor_op["op_id"],
          "date" => Date.to_iso8601(Date.utc_today()),
          "mode" => "UPI",
          "amount" => "1000",
          "allocations" => [%{"bill_ref" => bill_op["op_id"], "amount" => "1000"}]
        })

      [v, b, p] = send_ops(conn, [vendor_op, bill_op, payment_op])
      assert v["status"] == "applied"
      assert b["status"] == "applied", inspect(b)
      assert p["status"] == "applied", inspect(p)

      bill = Repo.get!(RealinvoiceCloud.Purchases.PurchaseBill, b["record"]["id"])
      assert bill.reference
      # Inter-state vendor: priced by the server, IGST on 2 × 1000.
      assert Decimal.equal?(bill.igst, Decimal.new("360.00"))
      assert b["record"]["reference"] == bill.reference
      assert Decimal.equal?(Decimal.new(b["record"]["outstanding"]), Decimal.new("2360.00"))
      assert Decimal.equal?(Decimal.new(p["record"]["amount"]), Decimal.new("1000"))
    end

    test "a bill without lines, or billing staff's purchase, is refused" do
      {conn, _} = signed_in("billing")
      vendor = vendor_fixture()

      [refused] =
        send_ops(conn, [
          op("bill.create", %{
            "vendor_id" => vendor.id,
            "bill_no" => "X",
            "bill_date" => Date.to_iso8601(Date.utc_today()),
            "lines" => [
              %{
                "category_id" => category_fixture().id,
                "description" => "x",
                "qty" => "1",
                "rate" => "1",
                "tax_rate" => "18"
              }
            ]
          })
        ])

      assert refused["status"] == "rejected"
      assert hd(refused["errors"]["base"]) =~ "role"

      {conn, _} = signed_in("purchase")

      [no_lines] =
        send_ops(conn, [
          op("bill.create", %{"vendor_id" => vendor.id, "bill_no" => "Y", "lines" => []})
        ])

      assert no_lines["status"] == "rejected"
    end
  end

  test "signing out tells the browser to erase what it holds" do
    user = user_fixture()
    conn = build_conn() |> log_in_user(user) |> delete(~p"/users/log-out")
    assert get_resp_header(conn, "clear-site-data") == [~s("cache", "storage")]
  end
end
