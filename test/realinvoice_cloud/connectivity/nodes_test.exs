defmodule RealinvoiceCloud.NodesTest do
  use RealinvoiceCloud.DataCase, async: true

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Connectivity.Node
  alias RealinvoiceCloud.Connectivity.Nodes
  alias RealinvoiceCloud.Connectivity.SecretVault

  describe "register_node/2" do
    test "returns the node and the one readable copy of its credentials" do
      assert {:ok, %Node{} = node, %{token: token, signing_secret: secret}} =
               Nodes.register_node(owner_scope(), %{name: "POS-01"})

      assert node.name == "POS-01"
      assert node.status == "active"
      assert node.signing_mode == "signed"
      assert String.starts_with?(token, "rin_")
      assert String.starts_with?(secret, "ris_")

      assert {:ok, bytes} =
               token |> String.replace_prefix("rin_", "") |> Base.url_decode64(padding: false)

      assert byte_size(bytes) == 32
    end

    test "stores only the token's hash and the secret encrypted" do
      {:ok, node, %{token: token, signing_secret: secret}} =
        Nodes.register_node(owner_scope(), %{name: "POS-01"})

      assert node.token_hash == :crypto.hash(:sha256, token)
      refute node.signing_secret_encrypted =~ secret
      assert {:ok, ^secret} = SecretVault.decrypt(node.signing_secret_encrypted)

      raw = Repo.one!(from n in "nodes", select: map(n, [:token_hash, :signing_secret_encrypted]))
      refute raw.token_hash == token
      refute raw.signing_secret_encrypted =~ secret
    end

    test "is owner only and audited" do
      assert {:error, :forbidden} =
               Nodes.register_node(scope_fixture("accountant"), %{name: "POS-01"})

      {:ok, _node, _} = Nodes.register_node(owner_scope(), %{name: "POS-02"})
      assert [%{action: "node.register"}] = RealinvoiceCloud.Audit.list_events(%{action: "node."})
    end

    test "validates the name" do
      assert {:error, cs} = Nodes.register_node(owner_scope(), %{})
      assert %{name: ["can't be blank"]} = errors_on(cs)
      assert {:error, cs} = Nodes.register_node(owner_scope(), %{name: "../../etc/passwd"})
      assert %{name: [_]} = errors_on(cs)
      assert {:error, cs} = Nodes.register_node(owner_scope(), %{name: "CLOUD"})
      assert %{name: ["is reserved for the back office"]} = errors_on(cs)
      {:ok, _, _} = Nodes.register_node(owner_scope(), %{name: "  POS-01  "})
      assert {:error, cs} = Nodes.register_node(owner_scope(), %{name: "POS-01"})
      assert %{name: ["has already been taken"]} = errors_on(cs)
    end
  end

  describe "authenticate/1" do
    test "finds the active desk for its token, and nothing else" do
      {node, token} = node_with_token()

      assert {:ok, %Node{id: id}, :current} = Nodes.authenticate(token)
      assert id == node.id
      assert :error = Nodes.authenticate(token <> "x")
      assert :error = Nodes.authenticate("rin_not-a-real-token")
      assert :error = Nodes.authenticate("")
      assert :error = Nodes.authenticate(nil)
    end

    test "refuses a revoked desk until it is reinstated" do
      {node, token} = revoked_node_with_token()
      assert :error = Nodes.authenticate(token)
      {:ok, _} = Nodes.reinstate_node(owner_scope(), node)
      assert {:ok, _, :current} = Nodes.authenticate(token)
    end

    test "refuses an expired token" do
      {node, token} = node_with_token()
      past = DateTime.add(DateTime.utc_now(:second), -60)
      {:ok, _} = Nodes.set_token_expiry(owner_scope(), node, past)

      assert :error = Nodes.authenticate(token)
    end
  end

  describe "rotate_credentials/2" do
    test "issues new credentials and honours the old ones only during the grace period" do
      {node, old} = signed_node()

      {:ok, rotated, new} = Nodes.rotate_credentials(owner_scope(), node)
      refute new.token == old.token

      assert {:ok, _, :current} = Nodes.authenticate(new.token)
      assert {:ok, _, :previous} = Nodes.authenticate(old.token)
      assert {:ok, secret} = Nodes.signing_secret(rotated, :previous)
      assert secret == old.signing_secret

      rotated
      |> Ecto.Changeset.change(previous_valid_until: DateTime.add(DateTime.utc_now(:second), -1))
      |> Repo.update!()

      assert :error = Nodes.authenticate(old.token)
    end

    test "gives a legacy desk a signing secret so it can move to signed" do
      {node, _token} = node_with_token()
      {:ok, rotated, _} = Nodes.rotate_credentials(owner_scope(), node)
      assert {:ok, signed} = Nodes.set_signing_mode(owner_scope(), rotated, "signed")
      assert signed.signing_mode == "signed"
    end
  end

  describe "touch_last_seen/1" do
    test "records when this desk, and only this desk, was last heard from" do
      node = node_fixture()
      other = node_fixture()

      assert %DateTime{} = Nodes.touch_last_seen(node).last_seen_at
      assert %DateTime{} = Nodes.get_node!(node.id).last_seen_at
      assert is_nil(Nodes.get_node!(other.id).last_seen_at)
    end
  end

  test "list and count" do
    node_fixture(%{name: "POS-01"})
    {node, _} = node_with_token(%{name: "POS-02"})
    {:ok, _} = Nodes.revoke_node(owner_scope(), node)

    assert [%{name: "POS-02"}, %{name: "POS-01"}] = Nodes.list_nodes()
    assert Nodes.count_active_nodes() == 1
  end
end
