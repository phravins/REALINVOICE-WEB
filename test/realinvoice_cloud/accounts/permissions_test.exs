defmodule RealinvoiceCloud.Accounts.PermissionsTest do
  use RealinvoiceCloud.DataCase, async: true

  import RealinvoiceCloud.AccountsFixtures

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.User

  @matrix %{
    "owner" => Permissions.actions(),
    "accountant" =>
      ~w(view_dashboard view_sales view_catalogue view_purchases view_reports export view_audit)a,
    "billing" =>
      ~w(view_dashboard view_sales manage_sales manage_receipts view_catalogue manage_catalogue)a,
    "purchase" => ~w(view_dashboard view_purchases manage_purchases view_catalogue)a
  }

  test "each role may do exactly what the matrix says" do
    for {role, allowed} <- @matrix, action <- Permissions.actions() do
      user = %User{role: role, active: true}
      assert Permissions.can?(user, action) == action in allowed, "#{role} / #{action}"
    end
  end

  test "an accountant can see and export everything but change nothing" do
    user = %User{role: "accountant", active: true}

    for action <-
          ~w(manage_sales manage_receipts manage_purchases manage_catalogue cancel_invoice delete_records)a do
      refute Permissions.can?(user, action)
    end
  end

  test "a deactivated account, or no account, may do nothing" do
    refute Permissions.can?(%User{role: "owner", active: false}, :view_dashboard)
    refute Permissions.can?(nil, :view_dashboard)
  end

  describe "user management" do
    test "the owner adds people with a role; others cannot" do
      assert {:error, :forbidden} =
               Accounts.create_user(scope_fixture("accountant"), %{
                 "email" => "x@y.in",
                 "password" => "long enough password",
                 "role" => "billing"
               })

      {:ok, user} =
        Accounts.create_user(owner_scope(), %{
          "email" => "clerk@example.com",
          "password" => "long enough password",
          "role" => "purchase"
        })

      assert user.role == "purchase"
      assert user.confirmed_at
    end

    test "deactivating signs the person out and stops sign-in" do
      owner = owner_scope()
      user = staff_user_fixture(%{role: "billing"})
      token = Accounts.generate_user_session_token(user)

      {:ok, {_saved, _tokens}} = Accounts.set_user_active(owner, user, false)

      refute Accounts.get_user_by_session_token(token)
      refute Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end

    test "nobody can change their own role or deactivate themselves" do
      owner = owner_scope()
      assert {:error, :self} = Accounts.update_user_role(owner, owner.user, "billing")
      assert {:error, :self} = Accounts.set_user_active(owner, owner.user, false)
    end
  end
end
