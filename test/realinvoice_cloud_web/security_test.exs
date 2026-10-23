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
  end
end
