defmodule RealinvoiceCloudWeb.SecurityTest do
  @moduledoc """
  Attacks against the web layer — uploads, response headers, what reaches the
  logs. Each was written to succeed against the code before its fix.
  """
  use RealinvoiceCloudWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures

  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloudWeb.Uploads

  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
       )

  describe "avatar uploads" do
    setup %{conn: conn} do
      user = user_fixture()
      %{conn: log_in_user(conn, user), user: user}
    end

    test "an HTML page named .png is refused", %{conn: conn, user: user} do
      {:ok, lv, _html} = live(conn, ~p"/profile")

      evil = ~s|<html><body><script>fetch("/users/settings")</script></body></html>|

      upload =
        file_input(lv, "#avatar-upload-form", :avatar, [
          %{name: "me.png", content: evil, type: "image/png"}
        ])

      render_upload(upload, "me.png")

      assert is_nil(Repo.reload!(user).avatar_path)
      assert render(lv) =~ "not a JPG, PNG or WebP image"
    end

    test "the stored name takes its extension from the bytes, not the client", %{
      conn: conn,
      user: user
    } do
      {:ok, lv, _html} = live(conn, ~p"/profile")

      # A real PNG that claims to be a JPEG is stored as what it is.
      upload =
        file_input(lv, "#avatar-upload-form", :avatar, [
          %{name: "me.jpg", content: @png, type: "image/jpeg"}
        ])

      render_upload(upload, "me.jpg")

      assert String.ends_with?(Repo.reload!(user).avatar_path, ".png")
    end
  end

  describe "Uploads.store_avatar/3" do
    test "recognises JPEG, PNG and WebP by their signatures" do
      dir = Path.join(System.tmp_dir!(), "sniff-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)

      samples = %{
        ".jpg" => <<0xFF, 0xD8, 0xFF, 0xE0, 0, 0>>,
        ".png" => @png,
        ".webp" => "RIFF" <> <<0, 0, 0, 0>> <> "WEBPVP8 "
      }

      for {ext, bytes} <- samples do
        path = Path.join(dir, "sample")
        File.write!(path, bytes)
        assert {:ok, "/uploads/avatars/" <> name} = Uploads.store_avatar(1, path, "x.bin")
        assert Path.extname(name) == ext
      end

      File.write!(Path.join(dir, "svg"), ~s|<svg xmlns="http://www.w3.org/2000/svg"/>|)

      assert {:error, :not_an_image} =
               Uploads.store_avatar(1, Path.join(dir, "svg"), "x.png")
    end
  end

  describe "serving uploads" do
    setup do
      dir = Path.join(Uploads.uploads_dir(), "avatars")
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "served-test.png"), @png)
      :ok
    end

    test "is sandboxed and never sniffed", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get("/uploads/avatars/served-test.png")

      assert conn.status == 200
      assert conn.resp_body == @png
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "default-src 'none'"
      assert csp =~ "sandbox"
    end

    test "is for signed-in staff only", %{conn: conn} do
      conn = get(conn, "/uploads/avatars/served-test.png")

      assert redirected_to(conn) == ~p"/users/log-in"
      refute conn.resp_body == @png
    end

    test "is not served by the public static plug either", %{conn: conn} do
      refute "uploads" in RealinvoiceCloudWeb.static_paths()
      assert conn |> get("/uploads/avatars/served-test.png") |> redirected_to()
    end

    test "cannot climb out of the uploads directory", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())

      assert_error_sent 400, fn -> get(conn, "/uploads/..%2f..%2fmix.exs") end
    end

    test "a file that is not there is a 404, not a page", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get("/uploads/avatars/nope.png")
      assert conn.status == 404
    end
  end

  describe "the content security policy" do
    test "is set on every page and admits no inline script", %{conn: conn} do
      conn = get(conn, ~p"/users/log-in")
      html = html_response(conn, 200)

      assert [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "default-src 'self'"
      assert csp =~ "script-src 'self';"
      refute csp =~ ~r/script-src[^;]*unsafe/
      assert csp =~ "object-src 'none'"
      assert csp =~ "frame-ancestors 'none'"

      # Every script on the page is a file from this origin, so the policy
      # costs nothing: an inline one would be refused by the browser.
      scripts = html |> LazyHTML.from_document() |> LazyHTML.query("script")
      assert Enum.count(scripts) > 0

      for script <- scripts do
        assert [_src] = LazyHTML.attribute(script, "src")
      end
    end
  end

  describe "logs" do
    test "never carry sign-in tokens, passwords or a desk's rows" do
      params = %{
        "user" => %{"token" => "magic-link-token", "password" => "hunter2hunter2"},
        "rows" => [%{"data" => %{"gstin" => "33AABCV1234M1Z7", "mobile" => "+91 98400 11223"}}]
      }

      filtered =
        Phoenix.Logger.filter_values(params, Application.get_env(:phoenix, :filter_parameters))

      logged = inspect(filtered)
      refute logged =~ "magic-link-token"
      refute logged =~ "hunter2"
      refute logged =~ "33AABCV1234M1Z7"
    end

    test "never carry a desk's rows in the desktop's own push format" do
      params = %{
        "node_id" => "POS-01",
        "rows" => [%{"table_name" => "customers", "payload" => %{"mobile" => "9840011223"}}]
      }

      filtered =
        Phoenix.Logger.filter_values(params, Application.get_env(:phoenix, :filter_parameters))

      refute inspect(filtered) =~ "9840011223"
    end
  end

  describe "merging customers" do
    test "only the owner can merge, from the page or the context" do
      c1 = RealinvoiceCloud.BillingFixtures.customer_fixture(%{name: "One", mobile: "9840055555"})
      c2 = RealinvoiceCloud.BillingFixtures.customer_fixture(%{name: "Two", mobile: "9840055555"})
      billing = user_fixture(%{role: "billing"})

      {:ok, lv, _html} = build_conn() |> log_in_user(billing) |> live("/customers/duplicates")
      refute has_element?(lv, "#keep-#{c1.id}")

      # A forged event from a billing user's page is refused by the context.
      render_hook(lv, "keep", %{"id" => to_string(c1.id), "mobile" => "9840055555"})
      assert Repo.get(RealinvoiceCloud.Sales.Customer, c2.id)
      assert Repo.get(RealinvoiceCloud.Sales.Customer, c1.id)
    end
  end

  describe "offline mode" do
    defp offline_conn(role) do
      user = user_fixture(%{role: role})
      conn = build_conn() |> log_in_user(user)
      %{"csrf_token" => token} = conn |> get("/app/offline/session") |> json_response(200)

      {conn |> recycle() |> log_in_user(user) |> Plug.Conn.put_req_header("x-csrf-token", token),
       user}
    end

    test "a role's offline copy holds only what that role may see" do
      RealinvoiceCloud.BillingFixtures.invoice_fixture()
      {conn, _} = offline_conn("purchase")

      snap = conn |> get("/app/offline/snapshot") |> json_response(200)
      refute Map.has_key?(snap, "customers")
      refute Map.has_key?(snap, "invoices")
      refute Map.has_key?(snap, "receipts")
    end

    test "one user cannot reach a record another user created offline" do
      {conn_a, _} = offline_conn("billing")
      {conn_b, _} = offline_conn("billing")
      op_id = Ecto.UUID.generate()

      [%{"status" => "applied"}] =
        conn_a
        |> post("/app/offline/push", %{
          "ops" => [
            %{
              "op_id" => op_id,
              "kind" => "customer.create",
              "payload" => %{"name" => "A's customer", "mobile" => "9000000123"}
            }
          ]
        })
        |> json_response(200)
        |> Map.fetch!("results")

      # B names A's operation to edit the record it created.
      [result] =
        conn_b
        |> post("/app/offline/push", %{
          "ops" => [
            %{
              "op_id" => Ecto.UUID.generate(),
              "kind" => "customer.update",
              "payload" => %{"ref" => op_id, "name" => "Taken over"}
            }
          ]
        })
        |> json_response(200)
        |> Map.fetch!("results")

      assert result["status"] == "waiting"

      assert Repo.get_by!(RealinvoiceCloud.Sales.Customer, mobile: "9000000123").name ==
               "A's customer"
    end

    test "the offline shell carries no business data and no inline script" do
      RealinvoiceCloud.BillingFixtures.customer_fixture(%{name: "Should Not Leak"})
      user = user_fixture()
      html = build_conn() |> log_in_user(user) |> get("/offline") |> html_response(200)

      refute html =~ "Should Not Leak"
      refute html =~ user.email
      scripts = html |> LazyHTML.from_document() |> LazyHTML.query("script")
      for script <- scripts, do: assert([_src] = LazyHTML.attribute(script, "src"))
    end
  end

  describe "two-way desk sync (v2)" do
    setup do
      {pos1, token1} = RealinvoiceCloud.NodesFixtures.node_with_token(%{name: "SEC-01"})
      {pos2, _token2} = RealinvoiceCloud.NodesFixtures.node_with_token(%{name: "SEC-02"})
      %{pos1: pos1, token1: token1, pos2: pos2}
    end

    defp v2_push(token, rows) do
      build_conn()
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Plug.Conn.put_req_header("authorization", "Bearer " <> token)
      |> post("/api/sync/v2", %{"node_id" => "SEC-02", "rows" => rows})
      |> json_response(200)
    end

    test "a desk cannot write as another desk or name this server's keys", ctx do
      uid = Ecto.UUID.generate()

      v2_push(ctx.token1, [
        %{
          "id" => 1,
          "table_name" => "customers",
          "row_id" => 7,
          "op" => "insert",
          "origin_node" => "SEC-02",
          "payload" => %{
            "uid" => uid,
            "name" => "Forged",
            "mobile" => "9000000000",
            "node_id" => ctx.pos2.id,
            "store_node_id" => "SEC-02",
            "client_id" => "victim",
            "origin_node" => "SEC-02"
          }
        }
      ])

      customer = Repo.get_by!(RealinvoiceCloud.Sales.Customer, uid: uid)
      assert customer.node_id == ctx.pos1.id
      assert customer.store_node_id == "SEC-01"
      assert customer.origin_node == "SEC-01"
      assert customer.client_id == "7"
    end

    test "a desk cannot win every future edit with a clock set years ahead", ctx do
      uid = Ecto.UUID.generate()
      years_ahead = System.system_time(:millisecond) + 10 * 365 * 24 * 3600 * 1000

      v2_push(ctx.token1, [
        %{
          "id" => 1,
          "table_name" => "items",
          "row_id" => 3,
          "op" => "insert",
          "updated_at_ms" => years_ahead,
          "payload" => %{"uid" => uid, "item_code" => "X1", "rate" => 1, "tax_rate" => 18}
        }
      ])

      item = Repo.get_by!(RealinvoiceCloud.Catalogue.Item, uid: uid)
      assert item.updated_at_ms <= System.system_time(:millisecond) + 5 * 60_000
    end

    test "a desk cannot attach a line to an item by this server's primary key", ctx do
      office_item = RealinvoiceCloud.BillingFixtures.item_fixture()

      [header, line] =
        v2_push(ctx.token1, [
          %{
            "id" => 1,
            "table_name" => "invoices",
            "row_id" => 30,
            "op" => "insert",
            "payload" => %{
              "uid" => Ecto.UUID.generate(),
              "invoice_no" => "S-1",
              "date" => "2026-12-08",
              "subtotal" => 10,
              "cgst" => 0.9,
              "sgst" => 0.9,
              "igst" => 0,
              "grand_total" => 11.8,
              "payment_type" => "cash"
            }
          },
          %{
            "id" => 2,
            "table_name" => "invoice_lines",
            "row_id" => 90,
            "op" => "insert",
            "payload" => %{
              "uid" => Ecto.UUID.generate(),
              "invoice_id" => 30,
              # This server's id for the office's item, not one the desk sent.
              "item_id" => office_item.id,
              "qty" => 1,
              "rate" => 10,
              "tax_rate" => 18,
              "line_total" => 10,
              "taxable_value" => 10
            }
          }
        ])["results"]

      assert header["status"] == "pending"
      assert line["status"] == "pending"
      refute Repo.exists?(RealinvoiceCloud.Sales.InvoiceLine)
    end
  end
end
