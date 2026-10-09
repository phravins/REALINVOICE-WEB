defmodule RealinvoiceCloudWeb.SettingsTabsTest do
  use RealinvoiceCloudWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures

  setup %{conn: conn} do
    user = user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  test "opens on the profile tab with the banner and avatar", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/settings")

    assert has_element?(lv, "#settings-profile svg")
    assert has_element?(lv, ~s{#settings-tab-profile[aria-current="page"]})
    assert has_element?(lv, ~s{#settings-profile a[href="/profile/edit"]})
  end

  test "the sidebar swaps to the settings sections with a way back", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/settings")

    assert has_element?(lv, "#main-sidebar #settings-tabs #settings-tab-profile")
    assert has_element?(lv, ~s{#main-sidebar #settings-back[href="/"]})
    refute has_element?(lv, "#main-sidebar #app-nav")

    {:ok, company, _html} = live(conn, ~p"/settings/company")
    assert has_element?(company, ~s{#settings-tab-company[aria-current="page"]})
  end

  test "each tab can be opened directly and by clicking", %{conn: conn} do
    for {tab, section} <- [
          {"account", "#settings-account"},
          {"appearance", "#settings-appearance"},
          {"desks", "#settings-desks"},
          {"about", "#settings-about"}
        ] do
      {:ok, lv, _html} = live(conn, ~p"/settings")

      {:ok, tab_view, _html} =
        lv
        |> element("#settings-tab-#{tab}")
        |> render_click()
        |> follow_redirect(conn, "/settings?tab=#{tab}")

      assert has_element?(tab_view, section)
    end
  end

  test "an unknown tab falls back to the profile tab", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/settings?tab=nonsense")

    assert has_element?(lv, "#settings-profile")
  end

  test "appearance offers light, dark and system", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/settings?tab=appearance")

    for theme <- ~w(light dark system) do
      assert has_element?(lv, ~s{#theme-#{theme}[data-phx-theme="#{theme}"]})
    end
  end

  test "account tab shows how this person signs in", %{conn: conn, user: user} do
    {:ok, _lv, html} = live(conn, ~p"/settings?tab=account")

    assert html =~ user.email
    assert html =~ "Signing in"
    assert html =~ ~s(href="/users/settings")
  end
end
