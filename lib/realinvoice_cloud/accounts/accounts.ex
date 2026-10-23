defmodule RealinvoiceCloud.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias RealinvoiceCloud.Repo

  alias RealinvoiceCloud.Accounts.{Permissions, Scope, User, UserToken, UserNotifier}
  alias RealinvoiceCloud.Audit

  ## Database getters

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = Repo.get_by(User, email: email)
    # The password is always checked, so a deactivated account answers in the
    # same time as an active one and gives nothing away.
    if User.valid_password?(user, password) and user.active, do: user
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id), do: Repo.get!(User, id)

  ## Account provisioning

  @doc """
  Creates a back-office account directly, with a password and a role.

  There is deliberately no public registration: this is an internal admin tool,
  so accounts are provisioned by an operator (see `priv/repo/seeds.exs`) rather
  than self-service. Provisioned accounts are marked confirmed on creation —
  nobody is going to click a confirmation link on the operator's behalf.

  ## Examples

      iex> create_staff_user(%{email: "admin@example.com", password: "...", role: "owner"})
      {:ok, %User{}}

      iex> create_staff_user(%{email: "nope"})
      {:error, %Ecto.Changeset{}}

  """
  def create_staff_user(attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end) |> Map.put_new("role", "billing")

    attrs
    |> new_user_changeset()
    |> Repo.insert()
  end

  defp new_user_changeset(attrs) do
    %User{}
    |> User.email_changeset(attrs)
    |> User.password_changeset(attrs)
    |> User.role_changeset(attrs)
    |> Ecto.Changeset.cast(attrs, [:name])
    |> User.confirm_changeset()
  end

  ## User management (owner)

  @doc "Every back-office account, owners first."
  def list_users do
    Repo.all(
      from u in User,
        order_by: [desc: u.active, asc: fragment("? <> 'owner'", u.role), asc: u.email]
    )
  end

  @doc "A changeset for the owner's new-user form."
  def change_new_user(attrs \\ %{}) do
    %User{}
    |> User.email_changeset(attrs, validate_unique: false)
    |> User.password_changeset(attrs, hash_password: false)
    |> User.role_changeset(Map.put_new(attrs, "role", "billing"))
    |> Ecto.Changeset.cast(attrs, [:name])
  end

  @doc """
  Creates an account with a role and an initial password. Owner only; the new
  user changes the password from their own settings.
  """
  def create_user(%Scope{} = scope, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_users) do
      Repo.transact(fn ->
        with {:ok, user} <- attrs |> new_user_changeset() |> Repo.insert() do
          Audit.record!(scope, "user.create", user,
            summary: "Added #{user.email} as #{Permissions.label(user.role)}"
          )

          {:ok, user}
        end
      end)
    end
  end

  @doc """
  Changes an account's role. Owner only; an owner cannot change their own role
  (so the last owner cannot lock everyone out). Signs the user out everywhere,
  so the new permissions apply at once.
  """
  def update_user_role(%Scope{} = scope, %User{} = user, role) do
    with :ok <- Permissions.authorize(scope, :manage_users),
         :ok <- not_self(scope, user) do
      changeset = User.role_changeset(user, %{role: role})

      Repo.transact(fn ->
        with {:ok, {saved, tokens}} <- update_user_and_delete_all_tokens(changeset) do
          Audit.record!(scope, "user.role", saved,
            summary: "Changed #{saved.email} to #{Permissions.label(saved.role)}",
            changes: Audit.diff(changeset)
          )

          {:ok, {saved, tokens}}
        end
      end)
    end
  end

  @doc """
  Activates or deactivates an account. Owner only, never yourself. A
  deactivated account cannot sign in and its sessions end immediately.
  """
  def set_user_active(%Scope{} = scope, %User{} = user, active?) when is_boolean(active?) do
    with :ok <- Permissions.authorize(scope, :manage_users),
         :ok <- not_self(scope, user) do
      changeset = Ecto.Changeset.change(user, active: active?)

      Repo.transact(fn ->
        with {:ok, {saved, tokens}} <- update_user_and_delete_all_tokens(changeset) do
          Audit.record!(scope, if(active?, do: "user.activate", else: "user.deactivate"), saved,
            summary: "#{if active?, do: "Reactivated", else: "Deactivated"} #{saved.email}"
          )

          {:ok, {saved, tokens}}
        end
      end)
    end
  end

  defp not_self(%Scope{user: %User{id: id}}, %User{id: id}), do: {:error, :self}
  defp not_self(_scope, _user), do: :ok

  ## Profile

  @doc """
  A changeset for the profile form.
  """
  def change_user_profile(%User{} = user, attrs \\ %{}) do
    User.profile_changeset(user, attrs)
  end

  @doc """
  Updates the parts of a profile a person edits themselves.
  """
  def update_user_profile(%User{} = user, attrs) do
    user
    |> User.profile_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Points a profile at a newly uploaded photo, or clears it with `nil`.

  The path is what the browser requests (`/uploads/avatars/…`); the file itself
  is written by the upload handler before this is called.
  """
  def update_user_avatar(%User{} = user, path) when is_binary(path) or is_nil(path) do
    user
    |> Ecto.Changeset.change(avatar_path: path)
    |> Repo.update()
  end

  @doc """
  Gives a person a new generated banner. The banner is never stored — it is
  drawn from (user id, seed) each time — so bumping the seed is the whole job.
  """
  def shuffle_banner(%User{} = user) do
    user
    |> Ecto.Changeset.change(banner_seed: (user.banner_seed || 0) + 1)
    |> Repo.update()
  end

  @doc """
  The name a person goes by: their profile name, or the part of their email
  before the @ when they have not set one.
  """
  def display_name(%User{name: name}) when is_binary(name) and name != "", do: name

  def display_name(%User{email: email}) do
    email
    |> String.split("@")
    |> hd()
    |> String.replace(~r/[._-]+/, " ")
    |> String.split()
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  ## Settings

  @doc """
  Checks whether the user is in sudo mode.

  The user is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(user, minutes \\ -20)

  def sudo_mode?(%User{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  See `RealinvoiceCloud.Accounts.User.email_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}, opts \\ []) do
    User.email_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    Repo.transact(fn ->
      with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
           %UserToken{sent_to: email} <- Repo.one(query),
           {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})),
           {_count, _result} <-
             Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context])) do
        {:ok, user}
      else
        _ -> {:error, :transaction_aborted}
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  See `RealinvoiceCloud.Accounts.User.password_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}, opts \\ []) do
    User.password_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user password.

  Returns a tuple with the updated user, as well as a list of expired tokens.

  ## Examples

      iex> update_user_password(user, %{password: ...})
      {:ok, {%User{}, [...]}}

      iex> update_user_password(user, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_user_password(user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_user_and_delete_all_tokens()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)

    case Repo.one(query) do
      {%User{active: true}, _inserted_at} = found -> found
      _inactive_or_missing -> nil
    end
  end

  @doc """
  Gets the user with the given magic link token.
  """
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {%User{active: true} = user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Logs the user in by magic link.

  There are three cases to consider:

  1. The user has already confirmed their email. They are logged in
     and the magic link is expired.

  2. The user has not confirmed their email and no password is set.
     In this case, the user gets confirmed, logged in, and all tokens -
     including session ones - are expired. In theory, no other tokens
     exist but we delete all of them for best security practices.

  3. The user has not confirmed their email but a password is set.
     This cannot happen in the default implementation but may be the
     source of security pitfalls. See the "Mixing magic link and password registration" section of
     `mix help phx.gen.auth`.
  """
  def login_user_by_magic_link(token) do
    {:ok, query} = UserToken.verify_magic_link_token_query(token)

    case Repo.one(query) do
      # Prevent session fixation attacks by disallowing magic links for unconfirmed users with password
      {%User{confirmed_at: nil, hashed_password: hash}, _token} when not is_nil(hash) ->
        raise """
        magic link log in is not allowed for unconfirmed users with a password set!

        This cannot happen with the default implementation, which indicates that you
        might have adapted the code to a different use case. Please make sure to read the
        "Mixing magic link and password registration" section of `mix help phx.gen.auth`.
        """

      {%User{active: false}, _token} ->
        {:error, :not_found}

      {%User{confirmed_at: nil} = user, _token} ->
        user
        |> User.confirm_changeset()
        |> update_user_and_delete_all_tokens()

      {user, token} ->
        Repo.delete!(token)
        {:ok, {user, []}}

      nil ->
        {:error, :not_found}
    end
  end

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/users/settings/confirm-email/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @max_login_links 3
  @login_link_window_minutes 15

  @doc """
  Delivers the magic link login instructions to the given user.

  At most #{@max_login_links} links are sent per person in any
  #{@login_link_window_minutes} minutes — counted from the unused link tokens
  already issued — so the form cannot be used to flood someone's inbox. Past
  that it returns `{:error, :rate_limited}` and sends nothing; the login screen
  shows the same message either way, so the limit reveals nothing about which
  emails have accounts.
  """
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    if recent_login_links(user) >= @max_login_links do
      {:error, :rate_limited}
    else
      {encoded_token, user_token} = UserToken.build_email_token(user, "login")
      Repo.insert!(user_token)
      UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
    end
  end

  defp recent_login_links(%User{id: user_id}) do
    since = DateTime.add(DateTime.utc_now(:second), -@login_link_window_minutes, :minute)

    from(t in UserToken,
      where: t.user_id == ^user_id and t.context == "login" and t.inserted_at > ^since
    )
    |> Repo.aggregate(:count)
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## Token helper

  defp update_user_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end
end
