defmodule RealinvoiceCloud.NodesFixtures do
  @moduledoc """
  Test helpers for billing desks (`RealinvoiceCloud.Connectivity.Nodes`).
  """

  alias RealinvoiceCloud.AccountsFixtures
  alias RealinvoiceCloud.Connectivity.Node
  alias RealinvoiceCloud.Connectivity.Nodes
  alias RealinvoiceCloud.Connectivity.Signature
  alias RealinvoiceCloud.Repo

  @doc """
  A desk that signs every request. Returns `{node, %{token:, signing_secret:}}`.
  """
  def signed_node(attrs \\ %{}) do
    attrs = Enum.into(attrs, %{name: "POS-#{System.unique_integer([:positive])}"})
    {:ok, node, credentials} = Nodes.register_node(AccountsFixtures.owner_scope(), attrs)
    {node, credentials}
  end

  @doc """
  A legacy desk (registered before signing existed): bearer token only.
  Returns `{node, token}`.
  """
  def node_with_token(attrs \\ %{}) do
    {node, credentials} = signed_node(attrs)
    node = node |> Node.signing_mode_changeset("legacy") |> Repo.update!()
    {node, credentials.token}
  end

  def node_fixture(attrs \\ %{}) do
    {node, _token} = node_with_token(attrs)
    node
  end

  def revoked_node_with_token(attrs \\ %{}) do
    {node, token} = node_with_token(attrs)
    {:ok, node} = Nodes.revoke_node(AccountsFixtures.owner_scope(), node)
    {node, token}
  end

  @doc """
  The headers a desk sends for a signed request, exactly as the protocol
  document describes them.
  """
  def signed_headers(credentials, method, path, body, opts \\ []) do
    timestamp = Keyword.get(opts, :timestamp, System.system_time(:second))

    nonce =
      Keyword.get(opts, :nonce, Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false))

    query = Keyword.get(opts, :query, "")
    canonical = Signature.canonical(method, path, query, timestamp, nonce, body)

    [
      {"authorization", "Bearer " <> credentials.token},
      {"x-ri-timestamp", Integer.to_string(timestamp)},
      {"x-ri-nonce", nonce},
      {"x-ri-signature", Signature.sign(credentials.signing_secret, canonical)}
    ]
  end
end
