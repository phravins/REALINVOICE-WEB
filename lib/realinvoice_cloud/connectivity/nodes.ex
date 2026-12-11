defmodule RealinvoiceCloud.Connectivity.Nodes do
  @moduledoc """
  Registering billing desks and authenticating them.

  Issuing credentials is the only moment they exist in readable form: the
  token is kept as a SHA-256, the signing secret encrypted. Rotation issues a
  new pair while the old pair keeps working for a grace period, so a desk can
  be updated without missing a sync. Every change here is owner-only and
  audited.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Connectivity.Node
  alias RealinvoiceCloud.Connectivity.SecretVault
  alias RealinvoiceCloud.Repo

  @rand_size 32
  @token_prefix "rin_"
  @secret_prefix "ris_"

  @doc """
  Registers a desk and returns `{:ok, node, %{token: _, signing_secret: _}}` —
  the one and only copy of its credentials. New desks must sign every request.
  """
  def register_node(%Scope{} = scope, attrs) do
    with :ok <- Permissions.authorize(scope, :manage_nodes) do
      credentials = new_credentials()

      changeset =
        %Node{}
        |> Node.registration_changeset(attrs)
        |> Node.put_credentials(
          hash_token(credentials.token),
          SecretVault.encrypt(credentials.signing_secret)
        )

      Repo.transact(fn ->
        with {:ok, node} <- Repo.insert(changeset) do
          Audit.record!(scope, "node.register", node,
            summary: "Registered billing desk #{node.name}"
          )

          {:ok, {node, credentials}}
        end
      end)
      |> case do
        {:ok, {node, credentials}} -> {:ok, node, credentials}
        error -> error
      end
    end
  end

  def change_node_registration(node \\ %Node{}, attrs \\ %{}),
    do: Node.registration_changeset(node, attrs)

  @doc """
  Issues a new token and signing secret. The previous pair keeps working for
  `rotation_grace_hours`, then stops. Returns the new credentials once.
  """
  def rotate_credentials(%Scope{} = scope, %Node{} = node) do
    with :ok <- Permissions.authorize(scope, :manage_nodes) do
      credentials = new_credentials()
      now = DateTime.utc_now(:second)

      changeset =
        Ecto.Changeset.change(node,
          token_hash: hash_token(credentials.token),
          signing_secret_encrypted: SecretVault.encrypt(credentials.signing_secret),
          previous_token_hash: node.token_hash,
          previous_signing_secret_encrypted: node.signing_secret_encrypted,
          previous_valid_until: DateTime.add(now, grace_hours() * 3600, :second),
          rotated_at: now
        )

      Repo.transact(fn ->
        with {:ok, saved} <- Repo.update(changeset) do
          Audit.record!(scope, "node.rotate", saved,
            summary:
              "Rotated credentials for #{saved.name}; the old ones work for #{grace_hours()} hours"
          )

          {:ok, saved}
        end
      end)
      |> case do
        {:ok, saved} -> {:ok, saved, credentials}
        error -> error
      end
    end
  end

  @doc "Switches a desk between `\"signed\"` and `\"legacy\"`."
  def set_signing_mode(%Scope{} = scope, %Node{} = node, mode) do
    with :ok <- Permissions.authorize(scope, :manage_nodes),
         :ok <-
           if(mode == "signed" and is_nil(node.signing_secret_encrypted),
             do: {:error, :no_secret},
             else: :ok
           ) do
      audited_update(
        scope,
        Node.signing_mode_changeset(node, mode),
        "node.signing_mode",
        &"Set #{&1.name} to #{&1.signing_mode} requests"
      )
    end
  end

  @doc "Sets (or clears) the date a desk's token stops working."
  def set_token_expiry(%Scope{} = scope, %Node{} = node, expires_at) do
    with :ok <- Permissions.authorize(scope, :manage_nodes) do
      audited_update(
        scope,
        Ecto.Changeset.change(node, token_expires_at: expires_at),
        "node.expiry",
        &"Set #{&1.name}'s token to expire #{&1.token_expires_at || "never"}"
      )
    end
  end

  @doc "Revokes a desk. Its credentials stop working on its next request."
  def revoke_node(%Scope{} = scope, %Node{} = node) do
    with :ok <- Permissions.authorize(scope, :manage_nodes) do
      audited_update(
        scope,
        Node.status_changeset(node, "revoked"),
        "node.revoke",
        &"Revoked #{&1.name}"
      )
    end
  end

  @doc "Puts a revoked desk back into service with the credentials it has."
  def reinstate_node(%Scope{} = scope, %Node{} = node) do
    with :ok <- Permissions.authorize(scope, :manage_nodes) do
      audited_update(
        scope,
        Node.status_changeset(node, "active"),
        "node.reinstate",
        &"Reinstated #{&1.name}"
      )
    end
  end

  @doc """
  Stops a desk syncing, without touching its credentials.

  Not the same as revoking, and deliberately not a third `status`. Revoking is
  a security action: the token stops working and the desk has to be issued a
  new one. Pausing is "stop sending for now" — a counter being rebuilt, a till
  that is double-posting, a shop shut for the season — and it has to be
  reversible with one switch.
  """
  def pause_node(%Scope{} = scope, %Node{} = node) do
    with :ok <- Permissions.authorize(scope, :manage_nodes) do
      audited_update(
        scope,
        Node.pause_changeset(node, true),
        "node.pause",
        &"Paused syncing for #{&1.name}"
      )
    end
  end

  @doc "Lets a paused desk sync again. Does not reinstate a revoked one."
  def resume_node(%Scope{} = scope, %Node{} = node) do
    with :ok <- Permissions.authorize(scope, :manage_nodes) do
      audited_update(
        scope,
        Node.pause_changeset(node, false),
        "node.resume",
        &"Resumed syncing for #{&1.name}"
      )
    end
  end

  defp audited_update(scope, changeset, action, summary) do
    Repo.transact(fn ->
      with {:ok, saved} <- Repo.update(changeset) do
        Audit.record!(scope, action, saved, summary: summary.(saved))
        {:ok, saved}
      end
    end)
  end

  @doc """
  Finds the active desk a token belongs to. Returns `{:ok, node, :current}`,
  `{:ok, node, :previous}` (an old token inside its rotation grace period), or
  `:error` — unknown, revoked, expired, or past its grace period alike.
  """
  def authenticate(token) when is_binary(token) and token != "" do
    hash = hash_token(token)
    now = DateTime.utc_now(:second)

    current =
      Repo.one(from n in Node, where: n.token_hash == ^hash and n.status == "active")

    cond do
      current && not expired?(current, now) ->
        {:ok, current, :current}

      current ->
        :error

      previous =
          Repo.one(
            from n in Node,
              where:
                n.previous_token_hash == ^hash and n.status == "active" and
                    n.previous_valid_until > ^now
          ) ->
        if expired?(previous, now), do: :error, else: {:ok, previous, :previous}

      true ->
        :error
    end
  end

  def authenticate(_token), do: :error

  defp expired?(%Node{token_expires_at: nil}, _now), do: false
  defp expired?(%Node{token_expires_at: at}, now), do: DateTime.compare(at, now) != :gt

  @doc "The signing secret matching the credentials a request used."
  def signing_secret(%Node{} = node, :current), do: decrypt(node.signing_secret_encrypted)

  def signing_secret(%Node{} = node, :previous),
    do: decrypt(node.previous_signing_secret_encrypted)

  defp decrypt(nil), do: :error
  defp decrypt(encrypted), do: SecretVault.decrypt(encrypted)

  @doc "Records that a desk just made a successful request."
  def touch_last_seen(%Node{} = node) do
    now = DateTime.utc_now(:second)
    {1, _} = Repo.update_all(from(n in Node, where: n.id == ^node.id), set: [last_seen_at: now])
    %{node | last_seen_at: now}
  end

  def list_nodes, do: Repo.all(from n in Node, order_by: [desc: n.inserted_at, desc: n.id])
  def get_node!(id), do: Repo.get!(Node, id)

  def count_active_nodes,
    do: Repo.aggregate(from(n in Node, where: n.status == "active"), :count)

  defp new_credentials do
    %{token: random(@token_prefix), signing_secret: random(@secret_prefix)}
  end

  # Recognisable prefixes make a leaked credential easy to spot in logs and
  # secret scanners, and tell an operator which is which.
  defp random(prefix),
    do: prefix <> Base.url_encode64(:crypto.strong_rand_bytes(@rand_size), padding: false)

  defp grace_hours do
    :realinvoice_cloud
    |> Application.get_env(RealinvoiceCloud.Connectivity, [])
    |> Keyword.get(:rotation_grace_hours, 24)
  end

  @doc false
  def hash_token(token), do: :crypto.hash(:sha256, token)
end
