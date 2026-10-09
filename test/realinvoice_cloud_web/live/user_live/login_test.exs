defmodule RealinvoiceCloudWeb.UserLive.LoginTest do
  use RealinvoiceCloudWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures

  describe "login page" do
    test "renders login page", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/users/log-in")

      assert html =~ "Log in to RealInvoice"
      refute html =~ "Sign up"
      refute html =~ "Email me a link"
      refute has_element?(lv, "#login_form_magic")
      assert has_element?(lv, ~s{#forgot-password-link[href="/users/forgot-password"]})
      assert has_element?(lv, ~s{#login-remember[name="user[remember_me]"]})
    end

    test "links the terms and privacy policy, readable while signed out", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      assert has_element?(lv, ~s{#login-legal #terms-link[href="/terms"]})
      assert has_element?(lv, ~s{#login-legal #privacy-link[href="/privacy"]})
      refute render(lv) =~ "There is no public sign-up"

      {:ok, terms, _html} =
        lv |> element("#terms-link") |> render_click() |> follow_redirect(conn, ~p"/terms")

      assert has_element?(terms, "#legal-terms")

      {:ok, privacy, _html} = live(conn, ~p"/privacy")
      assert has_element?(privacy, "#legal-privacy")
    end

    test "forgot password opens its own page", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      {:ok, forgot, _html} =
        lv
        |> element("#forgot-password-link")
        |> render_click()
        |> follow_redirect(conn, ~p"/users/forgot-password")

      assert has_element?(forgot, "#login_form_magic")
    end
  end

  describe "user login - magic link" do
    test "sends magic link email when user exists", %{conn: conn} do
      user = user_fixture()

      {:ok, lv, _html} = live(conn, ~p"/users/forgot-password")

      {:ok, _lv, html} =
        form(lv, "#login_form_magic", user: %{email: user.email})
        |> render_submit()
        |> follow_redirect(conn, ~p"/users/log-in")

      assert html =~ "If your email is in our system"

      assert RealinvoiceCloud.Repo.get_by!(RealinvoiceCloud.Accounts.UserToken, user_id: user.id).context ==
               "login"
    end

    test "does not disclose if user is registered", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/forgot-password")

      {:ok, _lv, html} =
        form(lv, "#login_form_magic", user: %{email: "idonotexist@example.com"})
        |> render_submit()
        |> follow_redirect(conn, ~p"/users/log-in")

      assert html =~ "If your email is in our system"
    end
  end

  describe "user login - password" do
    test "redirects if user logs in with valid credentials", %{conn: conn} do
      user = user_fixture() |> set_password()

      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      form =
        form(lv, "#login_form_password",
          user: %{email: user.email, password: valid_user_password(), remember_me: true}
        )

      conn = submit_form(form, conn)

      assert redirected_to(conn) == ~p"/"
    end

    test "redirects to login page with a flash error if credentials are invalid", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      form =
        form(lv, "#login_form_password", user: %{email: "test@email.com", password: "123456"})

      render_submit(form, %{user: %{remember_me: true}})

      conn = follow_trigger_action(form, conn)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
      assert redirected_to(conn) == ~p"/users/log-in"
    end
  end

  describe "login navigation" do
    test "offers no way to register an account", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/users/log-in")

      refute html =~ "Sign up"
      refute html =~ "/users/register"
    end

    test "has no registration route at all", %{conn: conn} do
      assert get(conn, "/users/register").status == 404
    end
  end

  describe "re-authentication (sudo mode)" do
    setup %{conn: conn} do
      user = user_fixture()
      %{user: user, conn: log_in_user(conn, user)}
    end

    test "shows login page with email filled in", %{conn: conn, user: user} do
      {:ok, _lv, html} = live(conn, ~p"/users/log-in")

      assert html =~ "Re-enter your password"
      refute html =~ "Register"
      refute html =~ "Email me a link"

      # SaladUI's input renders its attributes in its own order, so match on the
      # field identity and value rather than on an exact tag string.
      assert html =~ ~s(id="login-email")
      assert html =~ ~s(value="#{user.email}")
    end
  end
end
