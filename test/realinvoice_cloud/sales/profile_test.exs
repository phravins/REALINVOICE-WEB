defmodule RealinvoiceCloud.ProfileTest do
  # Not async: raising an invoice broadcasts on the shared billing topic.
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Sales

  describe "update_user_profile/2" do
    test "saves name, title and phone, trimmed" do
      user = user_fixture()

      {:ok, user} =
        Accounts.update_user_profile(user, %{
          "name" => "  Anitha Raman ",
          "job_title" => "Accounts manager",
          "phone" => "+91 98400 11223"
        })

      assert user.name == "Anitha Raman"
      assert user.job_title == "Accounts manager"
      assert user.phone == "+91 98400 11223"
    end

    test "a blanked field is cleared, not stored as whitespace" do
      {:ok, user} = Accounts.update_user_profile(user_fixture(), %{"name" => "Anitha"})
      {:ok, user} = Accounts.update_user_profile(user, %{"name" => "   "})

      assert user.name == nil
    end

    test "rejects a phone number with letters in it" do
      assert {:error, changeset} =
               Accounts.update_user_profile(user_fixture(), %{"phone" => "call me"})

      assert %{phone: [_message]} = errors_on(changeset)
    end

    test "cannot change the email or role through the profile" do
      user = user_fixture()

      {:ok, updated} =
        Accounts.update_user_profile(user, %{"email" => "x@example.com", "role" => "owner"})

      assert updated.email == user.email
      assert updated.role == user.role
    end
  end

  test "update_user_avatar/2 sets and clears the photo" do
    {:ok, user} = Accounts.update_user_avatar(user_fixture(), "/uploads/avatars/1-2.png")
    assert user.avatar_path == "/uploads/avatars/1-2.png"

    {:ok, user} = Accounts.update_user_avatar(user, nil)
    assert user.avatar_path == nil
  end

  test "shuffle_banner/1 moves to the next seed" do
    user = user_fixture()
    {:ok, once} = Accounts.shuffle_banner(user)
    {:ok, twice} = Accounts.shuffle_banner(once)

    assert once.banner_seed == user.banner_seed + 1
    assert twice.banner_seed == user.banner_seed + 2
  end

  test "display_name/1 prefers the profile name, else tidies the email" do
    assert Accounts.display_name(%Accounts.User{name: "Anitha Raman", email: "a@x.in"}) ==
             "Anitha Raman"

    assert Accounts.display_name(%Accounts.User{name: nil, email: "anitha.raman@x.in"}) ==
             "Anitha Raman"
  end

  describe "profile_stats/1 and recent_activity/1" do
    setup do
      item = item_fixture(%{rate: "1000.00", tax_rate: "18.00"})
      %{item: item, email: "anitha@osworks.in"}
    end

    defp raise_for(email, item, attrs \\ %{}) do
      {:ok, invoice} =
        Sales.create_manual_invoice(
          RealinvoiceCloud.AccountsFixtures.scope_for_email(email),
          Map.merge(
            %{
              payment_type: "Cash",
              lines: [%{item_id: item.id, qty: "1", rate: "1000.00", tax_rate: "18.00"}]
            },
            attrs
          )
        )

      invoice
    end

    test "counts only what this person raised, net of credits", %{item: item, email: email} do
      mine = raise_for(email, item)
      raise_for(email, item)
      raise_for("someone@else.in", item)
      credit_note_fixture(%{original_invoice_id: mine.id, grand_total: "180.00"})

      {:ok, _customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.scope_for_email(email), %{
          name: "Karpagam Traders"
        })

      stats = Sales.profile_stats(email)

      assert stats.invoice_count == 2
      # 2 x 1180.00 less 180.00 credited
      assert Decimal.equal?(stats.billed_all_time, Decimal.new("2180.00"))
      assert Decimal.equal?(stats.billed_this_month, Decimal.new("2180.00"))
      assert stats.invoices_this_month == 2
      assert stats.customer_count == 1
    end

    test "this month leaves earlier invoices out", %{item: item, email: email} do
      today = Date.utc_today()
      last_month = today |> Date.beginning_of_month() |> Date.add(-1)
      raise_for(email, item, %{date: last_month})
      raise_for(email, item, %{date: today})

      stats = Sales.profile_stats(email, today)

      assert stats.invoice_count == 2
      assert stats.invoices_this_month == 1
      assert Decimal.equal?(stats.billed_this_month, Decimal.new("1180.00"))
    end

    test "activity merges invoices and customers, newest first", %{item: item, email: email} do
      invoice = raise_for(email, item)

      {:ok, customer} =
        Sales.create_customer(RealinvoiceCloud.AccountsFixtures.scope_for_email(email), %{
          name: "Karpagam Traders"
        })

      raise_for("someone@else.in", item)

      activity = Sales.recent_activity(email)

      assert [{_, first}, {_, second}] = activity
      ids = [first.id, second.id]
      assert invoice.id in ids
      assert customer.id in ids
      assert Enum.all?(activity, fn {kind, _} -> kind in [:invoice, :customer] end)
    end

    test "someone with nothing done has zeroes, not errors" do
      stats = Sales.profile_stats("new@osworks.in")

      assert stats.invoice_count == 0
      assert Decimal.equal?(stats.billed_all_time, Decimal.new("0"))
      assert Sales.recent_activity("new@osworks.in") == []
    end
  end
end
