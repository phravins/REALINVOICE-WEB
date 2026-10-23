defmodule RealinvoiceCloud.SecurityTest do
  @moduledoc """
  Attacks against the domain layer, each written to succeed against the code
  as it was before the fix it guards. If one of these starts failing, a hole
  has been reopened.
  """
  # Not async: ingest and raising invoices broadcast on the shared billing topic.
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures
  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Accounts.UserToken
  alias RealinvoiceCloud.Catalogue
  alias RealinvoiceCloud.Connectivity.Ingest
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.CreditNoteLine
  alias RealinvoiceCloud.Sales.InvoiceLine
  alias RealinvoiceCloudWeb.Banner

  defp invoice_row(client_id, invoice_no, line) do
    %{
      "client_id" => client_id,
      "type" => "invoice",
      "data" => %{
        "invoice_no" => invoice_no,
        "date" => "2026-10-01",
        "subtotal" => "1000.00",
        "cgst" => "90.00",
        "sgst" => "90.00",
        "igst" => "0.00",
        "grand_total" => "1180.00",
        "payment_type" => "Cash",
        "lines" => [line]
      }
    }
  end

  defp item_row(client_id, code) do
    %{
      "client_id" => client_id,
      "type" => "item",
      "data" => %{"item_code" => code, "rate" => "1000.00", "tax_rate" => "18.00"}
    }
  end

  defp line(attrs) do
    Map.merge(
      %{"qty" => "1", "rate" => "1000.00", "tax_rate" => "18.00", "line_total" => "1000.00"},
      attrs
    )
  end

  describe "ingest: a desk cannot reach into another desk through nested lines" do
    test "a nested line cannot claim another desk's node id" do
      attacker = node_fixture(%{name: "POS-EVIL"})
      victim = node_fixture(%{name: "POS-GOOD"})

      # The attacker squats the victim's (node_id, client_id) slot for "l-1"...
      {:ok, _} =
        Ingest.ingest_batch(attacker, [
          item_row("i-1", "X-1"),
          invoice_row(
            "v-1",
            "RI-2026-0001",
            line(%{"client_id" => "l-1", "item_client_id" => "i-1", "node_id" => victim.id})
          )
        ])

      assert [stored] = Repo.all(InvoiceLine)
      assert stored.node_id == attacker.id

      # ...so the victim's own invoice using that client id must still land.
      {:ok, results} =
        Ingest.ingest_batch(victim, [
          item_row("i-1", "G-1"),
          invoice_row(
            "v-1",
            "RI-2026-0001",
            line(%{"client_id" => "l-1", "item_client_id" => "i-1"})
          )
        ])

      assert Enum.all?(results, &(&1.status == "accepted"))
    end

    test "a nested line cannot point at an item another desk owns" do
      node = node_fixture()
      office_item = item_fixture(%{store_node_id: "CLOUD", item_code: "OFFICE-1"})

      {:ok, [result]} =
        Ingest.ingest_batch(node, [
          invoice_row("v-1", "RI-2026-0001", line(%{"item_id" => office_item.id}))
        ])

      assert result.status == "rejected"
      refute Repo.exists?(from l in InvoiceLine, where: l.item_id == ^office_item.id)
    end

    test "a nested credit note line cannot claim another desk's node id either" do
      attacker = node_fixture(%{name: "POS-EVIL"})
      victim = node_fixture(%{name: "POS-GOOD"})

      {:ok, _} =
        Ingest.ingest_batch(attacker, [
          item_row("i-1", "X-1"),
          invoice_row("v-1", "RI-2026-0001", line(%{"item_client_id" => "i-1"})),
          %{
            "client_id" => "cn-1",
            "type" => "credit_note",
            "data" => %{
              "credit_note_no" => "CN-2026-0001",
              "date" => "2026-10-02",
              "original_invoice_client_id" => "v-1",
              "subtotal" => "1000.00",
              "cgst" => "90.00",
              "sgst" => "90.00",
              "igst" => "0.00",
              "grand_total" => "1180.00",
              "lines" => [
                line(%{"client_id" => "cl-1", "item_client_id" => "i-1", "node_id" => victim.id})
              ]
            }
          }
        ])

      assert [stored] = Repo.all(CreditNoteLine)
      assert stored.node_id == attacker.id
    end
  end

  describe "back-office writes cannot set a record's sync identity" do
    setup do
      %{desk: node_fixture(%{name: "POS-01"}), scope: owner_scope()}
    end

    test "a new customer ignores node_id and client_id", %{desk: desk, scope: scope} do
      {:ok, customer} =
        Sales.create_customer(scope, %{
          "name" => "Hijack Traders",
          "node_id" => desk.id,
          "client_id" => "c-1"
        })

      assert is_nil(customer.node_id)
      assert is_nil(customer.client_id)
      assert is_nil(Sales.get_by_client_id(:customer, desk.id, "c-1"))
    end

    test "editing a desk's customer cannot detach it from the desk", %{desk: desk, scope: scope} do
      customer = customer_fixture(%{store_node_id: "POS-01", node_id: desk.id, client_id: "c-1"})

      {:ok, updated} =
        Sales.update_customer(scope, customer, %{
          "name" => "Renamed",
          "node_id" => nil,
          "client_id" => "c-other"
        })

      assert updated.node_id == desk.id
      assert updated.client_id == "c-1"
    end

    test "a new item ignores node_id and client_id", %{desk: desk, scope: scope} do
      {:ok, item} =
        Catalogue.create_item(scope, %{
          "item_code" => "HIJACK",
          "hsn_sac" => "8471",
          "rate" => "1",
          "tax_rate" => "18",
          "node_id" => desk.id,
          "client_id" => "i-1"
        })

      assert is_nil(item.node_id)
      assert is_nil(item.client_id)
    end

    test "editing a desk's item cannot detach it from the desk", %{desk: desk, scope: scope} do
      item = item_fixture(%{store_node_id: "POS-01", node_id: desk.id, client_id: "i-1"})

      {:ok, updated} =
        Catalogue.update_item(scope, item, %{"node_id" => nil, "client_id" => "i-2"})

      assert updated.node_id == desk.id
      assert updated.client_id == "i-1"
    end
  end

  describe "a person's profile counts only what they did in the back office" do
    test "a desk cannot credit invoices or customers to a staff member" do
      user = user_fixture()
      desk = node_fixture()

      {:ok, _} =
        Ingest.ingest_batch(desk, [
          item_row("i-1", "X-1"),
          %{
            "client_id" => "c-1",
            "type" => "customer",
            "data" => %{"name" => "Forged", "created_by" => user.email}
          },
          invoice_row("v-1", "RI-2026-0001", line(%{"item_client_id" => "i-1"}))
          |> put_in(["data", "created_by"], user.email)
        ])

      stats = Sales.profile_stats(user.email)
      assert stats.invoice_count == 0
      assert stats.customer_count == 0
      assert Sales.recent_activity(user.email) == []
    end

    test "what they raised here still counts" do
      user = user_fixture()
      {:ok, _} = Sales.create_customer(user_scope_fixture(user), %{"name" => "Mine"})

      assert Sales.profile_stats(user.email).customer_count == 1
      assert [{:customer, _}] = Sales.recent_activity(user.email)
    end
  end

  describe "sign-in links are rate limited" do
    test "no more than three links per person in the window" do
      user = user_fixture()
      # user_fixture confirms via one link; start from a clean count.
      Repo.delete_all(from t in UserToken, where: t.user_id == ^user.id)

      for _ <- 1..3 do
        assert {:ok, _email} = Accounts.deliver_login_instructions(user, &"/l/#{&1}")
      end

      assert {:error, :rate_limited} = Accounts.deliver_login_instructions(user, &"/l/#{&1}")
      assert Repo.aggregate(from(t in UserToken, where: t.user_id == ^user.id), :count) == 3
    end

    test "links older than the window do not count" do
      user = user_fixture()
      Repo.delete_all(from t in UserToken, where: t.user_id == ^user.id)

      for _ <- 1..3, do: {:ok, _} = Accounts.deliver_login_instructions(user, &"/l/#{&1}")

      old = DateTime.add(DateTime.utc_now(:second), -16, :minute)
      Repo.update_all(from(t in UserToken, where: t.user_id == ^user.id), set: [inserted_at: old])

      assert {:ok, _} = Accounts.deliver_login_instructions(user, &"/l/#{&1}")
    end
  end

  describe "the generated banner" do
    test "refuses anything but numbers, since it is inlined as raw SVG" do
      assert_raise FunctionClauseError, fn -> Banner.svg(~s|"/><script>x</script>|, 0) end
      assert_raise FunctionClauseError, fn -> Banner.svg(1, "<script>") end
      assert Banner.svg(1, 0) =~ "<svg"
    end
  end
end
