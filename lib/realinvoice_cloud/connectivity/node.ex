defmodule RealinvoiceCloud.Connectivity.Node do
  @moduledoc """
  A billing desk entitled to sync with this server.

  A desk holds two credentials, both shown once when issued and never again:

    * an **API token**, which identifies the desk. Only its SHA-256 is stored.
      A token is 32 random bytes, so there is nothing to guess and no need for
      bcrypt's cost — and a plain hash makes the lookup a single indexed read.
    * a **signing secret**, the HMAC key for request signatures. The server must
      be able to use it, so it is kept encrypted (AES-256-GCM, see
      `RealinvoiceCloud.Connectivity.SecretVault`) rather than hashed.

  `signing_mode` is `"signed"` (every request must carry a valid signature) or
  `"legacy"` (a desk registered before signing existed: unsigned requests are
  still accepted, and flagged, until the owner switches it over).
  """
  use Ecto.Schema

  import Ecto.Changeset

  @statuses ~w(active revoked)
  @signing_modes ~w(signed legacy)

  def statuses, do: @statuses
  def signing_modes, do: @signing_modes

  schema "nodes" do
    field :name, :string
    field :token_hash, :binary, redact: true
    field :signing_secret_encrypted, :binary, redact: true
    field :signing_mode, :string, default: "signed"
    field :status, :string, default: "active"
    # Separate from `status` on purpose: pausing is "stop sending for now" and
    # leaves the credentials alone, while revoking is a security action that
    # takes them away. A desk can be both, and lifting one must not lift the
    # other.
    field :sync_paused, :boolean, default: false
    field :sync_paused_at, :utc_datetime
    field :last_seen_at, :utc_datetime
    field :token_expires_at, :utc_datetime
    field :rotated_at, :utc_datetime
    field :previous_token_hash, :binary, redact: true
    field :previous_signing_secret_encrypted, :binary, redact: true
    field :previous_valid_until, :utc_datetime

    # Reserved for multi-tenancy; nothing reads it yet.
    field :tenant_id, :string

    timestamps(type: :utc_datetime)
  end

  @doc """
  Validates a node being registered. The name is stamped on every row the desk
  sends, so it is held to the shape of a `store_node_id`.
  """
  def registration_changeset(node, attrs) do
    node
    |> cast(attrs, [:name, :tenant_id, :token_expires_at])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 2, max: 60)
    |> validate_format(:name, ~r/^[A-Za-z0-9][A-Za-z0-9 _-]*$/,
      message: "may use letters, digits, spaces, hyphens and underscores"
    )
    |> validate_exclusion(:name, ["CLOUD"], message: "is reserved for the back office")
    |> unique_constraint(:name)
  end

  @doc "Sets freshly issued credentials (hash and encrypted secret)."
  def put_credentials(changeset, token_hash, encrypted_secret) do
    changeset
    |> put_change(:token_hash, token_hash)
    |> put_change(:signing_secret_encrypted, encrypted_secret)
  end

  def status_changeset(node, status) when status in @statuses do
    node
    |> change(status: status)
    |> validate_inclusion(:status, @statuses)
  end

  def signing_mode_changeset(node, mode) do
    node
    |> change(signing_mode: mode)
    |> validate_inclusion(:signing_mode, @signing_modes)
  end

  @doc """
  Pauses or resumes a desk.

  `sync_paused_at` records when, so the Connectivity screen can say how long a
  desk has been quiet — a desk paused this morning and one paused in March are
  not the same situation, and only one of them is probably a mistake.
  """
  def pause_changeset(node, paused) when is_boolean(paused) do
    change(node,
      sync_paused: paused,
      sync_paused_at: if(paused, do: DateTime.utc_now(:second), else: nil)
    )
  end

  @doc """
  Whether this node's credentials are in force.

  Says nothing about pausing: a paused desk is still a desk in good standing,
  and the two questions are answered separately so that neither can be mistaken
  for the other.
  """
  def active?(%__MODULE__{status: "active"}), do: true
  def active?(%__MODULE__{}), do: false

  @doc "Whether this node may sync right now — credentials in force AND not paused."
  def syncing?(%__MODULE__{} = node), do: active?(node) and not paused?(node)

  @doc "Whether the office has told this desk to stop sending for now."
  def paused?(%__MODULE__{sync_paused: true}), do: true
  def paused?(%__MODULE__{}), do: false
end
