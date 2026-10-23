defmodule RealinvoiceCloud.AccountsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `RealinvoiceCloud.Accounts` context.
  """

  import Ecto.Query

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Accounts.User
  alias RealinvoiceCloud.Repo

  def unique_user_email, do: "user#{System.unique_integer()}@example.com"
  def valid_user_password, do: "hello world!"

  def valid_user_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      email: unique_user_email()
    })
  end

  @doc """
  A user with no password and no confirmation.

  Inserted directly rather than through the context: there is no public
  registration in this app, so the only context function that creates a user
  (`Accounts.create_staff_user/1`) always sets a password and confirms.
  """
  def unconfirmed_user_fixture(attrs \\ %{}) do
    {:ok, user} =
      %User{}
      |> User.email_changeset(valid_user_attributes(attrs))
      |> Repo.insert()

    user
  end

  @doc """
  A provisioned back-office account, the way `priv/repo/seeds.exs` makes one.
  """
  def staff_user_fixture(attrs \\ %{}) do
    {:ok, user} =
      attrs
      |> Enum.into(%{email: unique_user_email(), password: valid_user_password()})
      |> Accounts.create_staff_user()

    user
  end

  @doc """
  A confirmed user. Owner unless `:role` says otherwise, so a page test reaches
  every screen; role tests pass the role they check.
  """
  def user_fixture(attrs \\ %{}) do
    {role, attrs} = attrs |> Map.new() |> Map.pop(:role, "owner")
    user = unconfirmed_user_fixture(attrs)
    user = user |> User.role_changeset(%{role: role}) |> Repo.update!()

    token =
      extract_user_token(fn url ->
        Accounts.deliver_login_instructions(user, url)
      end)

    {:ok, {user, _expired_tokens}} =
      Accounts.login_user_by_magic_link(token)

    user
  end

  def user_scope_fixture do
    user = user_fixture()
    user_scope_fixture(user)
  end

  @doc "A scope for a fresh user with this role (default owner)."
  def scope_fixture(role \\ "owner"), do: Scope.for_user(user_fixture(%{role: role}))

  @doc "A scope for a fresh owner — what most context tests act as."
  def owner_scope, do: scope_fixture("owner")

  @doc "An owner scope for the user with this email, created on first use."
  def scope_for_email(email) do
    user = Accounts.get_user_by_email(email) || user_fixture(%{email: email})
    Scope.for_user(user)
  end

  def user_scope_fixture(user) do
    Scope.for_user(user)
  end

  def set_password(user) do
    {:ok, {user, _expired_tokens}} =
      Accounts.update_user_password(user, %{password: valid_user_password()})

    user
  end

  def extract_user_token(fun) do
    {:ok, captured_email} = fun.(&"[TOKEN]#{&1}[TOKEN]")
    [_, token | _] = String.split(captured_email.text_body, "[TOKEN]")
    token
  end

  def override_token_authenticated_at(token, authenticated_at) when is_binary(token) do
    RealinvoiceCloud.Repo.update_all(
      from(t in Accounts.UserToken,
        where: t.token == ^token
      ),
      set: [authenticated_at: authenticated_at]
    )
  end

  def generate_user_magic_link_token(user) do
    {encoded_token, user_token} = Accounts.UserToken.build_email_token(user, "login")
    RealinvoiceCloud.Repo.insert!(user_token)
    {encoded_token, user_token.token}
  end

  def offset_user_token(token, amount_to_add, unit) do
    dt = DateTime.add(DateTime.utc_now(:second), amount_to_add, unit)

    RealinvoiceCloud.Repo.update_all(
      from(ut in Accounts.UserToken, where: ut.token == ^token),
      set: [inserted_at: dt, authenticated_at: dt]
    )
  end
end
