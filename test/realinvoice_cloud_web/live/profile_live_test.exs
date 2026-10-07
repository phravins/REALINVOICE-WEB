defmodule RealinvoiceCloudWeb.ProfileLiveTest do
  use RealinvoiceCloudWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Repo

  # A real 1x1 PNG, so the upload is an actual image rather than a label on bytes.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
       )

  setup %{conn: conn} do
    user = user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  test "shows the banner, initials, name and quick actions", %{conn: conn, user: user} do
    {:ok, lv, html} = live(conn, ~p"/profile")

    assert has_element?(lv, "#profile-banner svg")
    assert has_element?(lv, "#profile-avatar")
    assert html =~ Accounts.display_name(user)
    assert has_element?(lv, ~s{#quick-actions a[href="/invoices/new"]})
    assert has_element?(lv, ~s{#quick-actions a[href="/customers/new"]})
    assert has_element?(lv, ~s{#quick-actions a[href="/items/new"]})
    assert html =~ "Nothing yet"
  end

  test "shows this person's stats and recent work", %{conn: conn, user: user} do
    item = item_fixture(%{rate: "1000.00", tax_rate: "18.00"})

    {:ok, invoice} =
      Sales.create_manual_invoice(RealinvoiceCloud.Accounts.Scope.for_user(user), %{
        payment_type: "Cash",
        lines: [%{item_id: item.id, qty: "1", rate: "1000.00", tax_rate: "18.00"}]
      })

    {:ok, customer} =
      Sales.create_customer(RealinvoiceCloud.AccountsFixtures.scope_for_email(user.email), %{
        name: "Karpagam Traders"
      })

    {:ok, lv, _html} = live(conn, ~p"/profile")

    stats = lv |> element("#profile-stats") |> render()
    assert stats =~ "₹1,180.00"
    assert stats =~ "Customers added"

    activity = lv |> element("#profile-activity") |> render()
    assert activity =~ invoice.invoice_no
    assert activity =~ customer.name
  end

  test "edits name, title and phone", %{conn: conn, user: user} do
    {:ok, lv, _html} = live(conn, ~p"/profile/edit")

    lv
    |> form("#profile-form", %{
      "user" => %{
        "name" => "Anitha Raman",
        "job_title" => "Accounts manager",
        "phone" => "+91 90000 12345"
      }
    })
    |> render_submit()

    assert_patch(lv, ~p"/profile")
    assert render(lv) =~ "Anitha Raman"

    user = Repo.reload!(user)
    assert user.name == "Anitha Raman"
    assert user.job_title == "Accounts manager"
  end

  test "rejects a phone with letters", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/profile/edit")

    html = lv |> form("#profile-form", %{"user" => %{"phone" => "call me"}}) |> render_change()

    assert html =~ "may only contain digits"
  end

  test "shuffling draws a new banner", %{conn: conn, user: user} do
    {:ok, lv, _html} = live(conn, ~p"/profile")
    before = lv |> element("#profile-banner") |> render()

    lv |> element("#shuffle-banner") |> render_click()

    refute lv |> element("#profile-banner") |> render() == before
    assert Repo.reload!(user).banner_seed == user.banner_seed + 1
  end

  test "uploading a photo replaces the initials, everywhere", %{conn: conn, user: user} do
    {:ok, lv, _html} = live(conn, ~p"/profile")

    photo =
      file_input(lv, "#avatar-upload-form", :avatar, [
        %{name: "me.png", content: @png, type: "image/png"}
      ])

    render_upload(photo, "me.png")

    user = Repo.reload!(user)
    assert "/uploads/avatars/" <> _ = user.avatar_path

    assert File.exists?(
             Path.join(
               RealinvoiceCloudWeb.Uploads.uploads_dir(),
               String.trim_leading(user.avatar_path, "/uploads")
             )
           )

    # The page and the top bar both show it now.
    assert has_element?(lv, ~s{#profile-avatar img[src="#{user.avatar_path}"]})
    assert has_element?(lv, ~s{#account-menu img[src="#{user.avatar_path}"]})
  end

  test "refuses a file that is not an image", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/profile")

    doc =
      file_input(lv, "#avatar-upload-form", :avatar, [
        %{name: "notes.txt", content: "hello", type: "text/plain"}
      ])

    assert {:error, [[_ref, :not_accepted]]} = render_upload(doc, "notes.txt")
  end

  test "removing the photo brings the initials back", %{conn: conn, user: user} do
    {:ok, _} = Accounts.update_user_avatar(user, "/uploads/avatars/gone.png")
    {:ok, lv, _html} = live(conn, ~p"/profile")

    lv |> element("#remove-photo") |> render_click()

    assert Repo.reload!(user).avatar_path == nil
    refute has_element?(lv, "#profile-avatar img")
  end

  test "is in the account menu", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/")

    assert has_element?(lv, ~s{#account-menu a[href="/profile"]})
  end
end
