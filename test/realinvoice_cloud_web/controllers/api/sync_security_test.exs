defmodule RealinvoiceCloudWeb.Api.SyncSecurityTest do
  @moduledoc """
  Desk sync authentication: signatures, replay protection, HTTPS-only, rate
  limits, credential rotation — and the web → desk pull.
  """
  use RealinvoiceCloudWeb.ConnCase, async: false

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures
  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Connectivity.Nodes
  alias RealinvoiceCloud.Connectivity.RateLimiter
  alias RealinvoiceCloud.Sales.Receipts

  @path "/api/sync/ingest"

  defp body do
    Jason.encode!(%{
      "rows" => [
        %{"client_id" => "c-1", "type" => "customer", "data" => %{"name" => "Signed Traders"}}
      ]
    })
  end

  defp post_raw(headers, body, path \\ @path) do
    headers
    |> Enum.reduce(build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> put_req_header("content-type", "application/json")
    |> post(path, body)
  end

  defp get_signed(credentials, query) do
    credentials
    |> signed_headers("GET", "/api/sync/pull", "", query: query)
    |> Enum.reduce(build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> get("/api/sync/pull?" <> query)
  end

  describe "a signed desk" do
    setup do
      {node, credentials} = signed_node()
      %{node: node, credentials: credentials}
    end

    test "is accepted with a valid signature", %{credentials: creds} do
      conn = post_raw(signed_headers(creds, "POST", @path, body()), body())
      assert %{"batch" => %{"accepted" => 1}} = json_response(conn, 200)
    end

    test "is refused without a signature", %{credentials: creds} do
      conn = post_raw([{"authorization", "Bearer " <> creds.token}], body())
      assert json_response(conn, 401)["error"] == "signature_required"
    end

    test "is refused when the body was altered in transit", %{credentials: creds} do
      headers = signed_headers(creds, "POST", @path, body())
      tampered = String.replace(body(), "Signed Traders", "Forged Traders")

      assert json_response(post_raw(headers, tampered), 401)["error"] == "bad_signature"
    end

    test "is refused when signed with the wrong secret", %{credentials: creds} do
      headers = signed_headers(%{creds | signing_secret: "ris_wrong"}, "POST", @path, body())
      assert json_response(post_raw(headers, body()), 401)["error"] == "bad_signature"
    end

    test "cannot replay a captured request", %{credentials: creds} do
      headers = signed_headers(creds, "POST", @path, body())
      assert json_response(post_raw(headers, body()), 200)
      assert json_response(post_raw(headers, body()), 401)["error"] == "replayed"
    end

    test "is refused with a stale timestamp", %{credentials: creds} do
      old = System.system_time(:second) - 3600
      headers = signed_headers(creds, "POST", @path, body(), timestamp: old)
      assert json_response(post_raw(headers, body()), 401)["error"] == "stale_timestamp"
    end

    test "keeps working through a credential rotation's grace period", %{
      node: node,
      credentials: old
    } do
      {:ok, _node, new} = Nodes.rotate_credentials(owner_scope(), node)

      assert json_response(post_raw(signed_headers(old, "POST", @path, body()), body()), 200)
      assert json_response(post_raw(signed_headers(new, "POST", @path, body()), body()), 200)
    end
  end

  describe "a legacy desk" do
    test "may still send unsigned requests, flagged with a warning" do
      {_node, token} = node_with_token()
      conn = post_raw([{"authorization", "Bearer " <> token}], body())

      assert json_response(conn, 200)
      assert [_warning] = get_resp_header(conn, "x-ri-warning")
    end

    test "is audited per batch, without row contents" do
      {_node, token} = node_with_token()
      post_raw([{"authorization", "Bearer " <> token}], body())

      assert [event] = RealinvoiceCloud.Audit.list_events(%{action: "sync.ingest"})
      assert event.summary =~ "1 accepted"
      refute inspect(event.changes) =~ "Signed Traders"
    end
  end

  describe "transport and limits" do
    setup do
      original = Application.get_env(:realinvoice_cloud, RealinvoiceCloud.Connectivity)

      on_exit(fn ->
        Application.put_env(:realinvoice_cloud, RealinvoiceCloud.Connectivity, original)
      end)

      RateLimiter.reset()
      %{original: original}
    end

    test "plain HTTP is refused, never redirected", %{original: original} do
      Application.put_env(
        :realinvoice_cloud,
        RealinvoiceCloud.Connectivity,
        Keyword.put(original, :require_https, true)
      )

      {_node, creds} = signed_node()

      conn = post_raw(signed_headers(creds, "POST", @path, body()), body())
      assert json_response(conn, 403)["error"] == "https_required"

      proxied =
        post_raw(
          [{"x-forwarded-proto", "https"} | signed_headers(creds, "POST", @path, body())],
          body()
        )

      assert json_response(proxied, 200)
    end

    test "repeated bad tokens from one address are throttled", %{original: original} do
      Application.put_env(
        :realinvoice_cloud,
        RealinvoiceCloud.Connectivity,
        Keyword.put(original, :auth_failures_per_minute, 2)
      )

      statuses =
        for _ <- 1..3, do: post_raw([{"authorization", "Bearer rin_nope"}], body()).status

      assert statuses == [401, 401, 429]
    end

    test "a desk over its request limit gets 429 with retry-after", %{original: original} do
      Application.put_env(
        :realinvoice_cloud,
        RealinvoiceCloud.Connectivity,
        Keyword.put(original, :requests_per_minute, 1)
      )

      {_node, token} = node_with_token()

      assert post_raw([{"authorization", "Bearer " <> token}], body()).status == 200
      limited = post_raw([{"authorization", "Bearer " <> token}], body())
      assert limited.status == 429
      assert [_seconds] = get_resp_header(limited, "retry-after")
    end

    # The desktop polls every 2 seconds and sends a push and a pull each time, so an
    # idle desk already makes 60 requests a minute. A limit at that rate leaves no room
    # to page through a backlog or answer Sync Now, and the desk sees 429s for nothing.
    test "the shipped limit leaves a desk on the desktop's default poll room to spare" do
      desk_rate_when_idle = div(60, 2) * 2

      for env <- [:dev, :prod] do
        limit =
          "config/config.exs"
          |> Config.Reader.read!(env: env)
          |> get_in([:realinvoice_cloud, RealinvoiceCloud.Connectivity, :requests_per_minute])

        assert limit >= 2 * desk_rate_when_idle, "#{env}: #{limit} a minute per desk"
      end
    end
  end

  describe "pull" do
    test "returns office records, this desk's payment status, and pages with a cursor" do
      {node, creds} = signed_node()
      owner = owner_scope()

      {:ok, _} = RealinvoiceCloud.Sales.create_customer(owner, %{name: "Office Customer"})

      {:ok, _} =
        RealinvoiceCloud.Catalogue.create_item(owner, %{
          item_code: "SVC-1",
          rate: "100",
          tax_rate: "18",
          hsn_sac: "998314"
        })

      desk_customer = customer_fixture(%{store_node_id: node.name})

      invoice =
        invoice_fixture(%{
          customer_id: desk_customer.id,
          store_node_id: node.name,
          node_id: node.id,
          client_id: "inv-1",
          payment_type: "Credit"
        })

      {:ok, _} =
        Receipts.create_receipt(owner, %{
          customer_id: desk_customer.id,
          date: Date.utc_today(),
          mode: "UPI",
          amount: "100",
          allocations: [%{invoice_id: invoice.id, amount: "100"}]
        })

      page1 = json_response(get_signed(creds, "limit=1"), 200)
      assert [%{"type" => _}] = page1["changes"]
      assert page1["has_more"]
      assert page1["desk"]["name"] == node.name

      all =
        Stream.unfold(page1, fn
          nil ->
            nil

          %{"has_more" => false} = page ->
            {page["changes"], nil}

          page ->
            {page["changes"],
             json_response(get_signed(creds, "limit=1&cursor=" <> page["next_cursor"]), 200)}
        end)
        |> Enum.concat()

      types = Enum.map(all, & &1["type"])
      assert "customer" in types
      assert "item" in types
      assert length(all) == length(Enum.uniq_by(all, &{&1["type"], &1["cloud_id"]}))

      status = Enum.find(all, &(&1["type"] == "payment_status"))
      assert status["data"]["invoice_client_id"] == "inv-1"
      assert status["data"]["received"] == "100.00"

      refute Enum.any?(all, &(&1["data"]["name"] == desk_customer.name))
    end

    test "never shows another desk's payment status" do
      {_mine, creds} = signed_node()
      other = node_fixture()
      customer = customer_fixture()

      invoice =
        invoice_fixture(%{customer_id: customer.id, node_id: other.id, payment_type: "Credit"})

      {:ok, _} =
        Receipts.create_receipt(owner_scope(), %{
          customer_id: customer.id,
          date: Date.utc_today(),
          mode: "Cash",
          amount: "10",
          allocations: [%{invoice_id: invoice.id, amount: "10"}]
        })

      changes = json_response(get_signed(creds, "limit=500"), 200)["changes"]
      refute Enum.any?(changes, &(&1["type"] == "payment_status"))
    end

    test "tells a desk when the owner cancels one of its invoices, and only that desk" do
      {mine, creds} = signed_node()
      other = node_fixture()

      ours = invoice_fixture(%{node_id: mine.id, client_id: "inv-cancel-1"})
      theirs = invoice_fixture(%{node_id: other.id, client_id: "inv-cancel-2"})

      {:ok, _} = RealinvoiceCloud.Sales.cancel_invoice(owner_scope(), ours, "Duplicate")
      {:ok, _} = RealinvoiceCloud.Sales.cancel_invoice(owner_scope(), theirs, "Duplicate")

      changes = json_response(get_signed(creds, "limit=500"), 200)["changes"]

      assert [
               %{
                 "data" => %{
                   "invoice_client_id" => "inv-cancel-1",
                   "status" => "cancelled",
                   "cancel_reason" => "Duplicate"
                 }
               }
             ] = Enum.filter(changes, &(&1["type"] == "invoice_status"))
    end

    test "rejects a forged cursor" do
      {_node, creds} = signed_node()
      assert json_response(get_signed(creds, "cursor=not-a-cursor"), 400)["error"] == "bad_cursor"
    end
  end
end
