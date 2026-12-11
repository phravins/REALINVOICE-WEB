defmodule RealinvoiceCloudWeb.SyncPauseTest do
  @moduledoc """
  Pausing a desk from the back office.

  Pausing and revoking are different things and the tests keep them apart on
  purpose. Revoking is a security action: the credentials stop working and the
  desk has to be re-registered. Pausing is "stop sending for now" — a counter
  being rebuilt, a till that is double-posting, a shop shut for the season — and
  it has to be reversible with one switch and no new credential.
  """
  use RealinvoiceCloudWeb.ConnCase, async: true

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Connectivity.Node
  alias RealinvoiceCloud.Connectivity.Nodes

  setup do
    {till, token} = node_with_token(%{name: "POS-01"})
    %{till: till, token: token}
  end

  defp api(token) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  defp pull(token), do: api(token) |> post(~p"/api/sync/v2/pull", %{"cursor" => 0})

  defp push(token) do
    api(token)
    |> post(~p"/api/sync/v2", %{
      "node_id" => "POS-01",
      "sent_at" => "2026-12-10T10:15:00+05:30",
      "rows" => []
    })
  end

  describe "a paused desk" do
    test "is refused, in both directions, with a reason it can act on", %{
      till: till,
      token: token
    } do
      assert json_response(pull(token), 200)

      {:ok, _} = Nodes.pause_node(owner_scope(), till)

      for conn <- [pull(token), push(token)] do
        body = json_response(conn, 423)
        assert body["error"] == "paused"
        # Not "unauthorized": the desk's credentials are fine, and telling it
        # otherwise would send somebody off rotating a token that works.
        assert body["detail"] =~ "back office"
      end
    end

    test "keeps its credentials, and syncs again the moment it is resumed", %{
      till: till,
      token: token
    } do
      {:ok, paused} = Nodes.pause_node(owner_scope(), till)
      assert json_response(pull(token), 423)

      # The whole point: no rotation, no re-registration, same token.
      {:ok, _} = Nodes.resume_node(owner_scope(), paused)
      assert json_response(pull(token), 200)
    end

    test "is still authenticated first, so pausing is no way round the checks", %{
      till: till,
      token: token
    } do
      {:ok, _} = Nodes.pause_node(owner_scope(), till)

      # A bad token on a paused desk is still 401, not 423 — the pause check sits
      # at the END of the chain, after HTTPS, the token, the rate limit and the
      # signature, so it can never be used to skip any of them.
      assert json_response(pull(token <> "-wrong"), 401)
    end
  end

  describe "pausing and revoking are independent" do
    test "a paused desk that is then revoked stays refused after resuming", %{
      till: till,
      token: token
    } do
      {:ok, paused} = Nodes.pause_node(owner_scope(), till)
      {:ok, revoked} = Nodes.revoke_node(owner_scope(), paused)

      assert json_response(pull(token), 401), "revoked is revoked"

      # Resuming lifts the pause and NOTHING else. A revoked desk must not come
      # back into service because somebody flipped the other switch.
      {:ok, resumed} = Nodes.resume_node(owner_scope(), revoked)
      refute resumed.sync_paused
      assert resumed.status == "revoked"
      assert json_response(pull(token), 401)
    end

    test "the two questions are answered separately", %{till: till} do
      assert Node.active?(till)
      refute Node.paused?(till)
      assert Node.syncing?(till)

      {:ok, paused} = Nodes.pause_node(owner_scope(), till)
      assert Node.active?(paused), "a paused desk is still in good standing"
      assert Node.paused?(paused)
      refute Node.syncing?(paused), "but it may not sync"
    end
  end

  describe "who may pause" do
    test "only a role that manages desks", %{till: till} do
      for role <- ["billing", "purchase", "accountant"] do
        assert {:error, _} = Nodes.pause_node(scope_fixture(role), till)
      end

      assert {:ok, _} = Nodes.pause_node(owner_scope(), till)
    end
  end

  test "pausing records when, so the office can see how long it has been quiet", %{till: till} do
    {:ok, paused} = Nodes.pause_node(owner_scope(), till)
    assert %DateTime{} = paused.sync_paused_at

    {:ok, resumed} = Nodes.resume_node(owner_scope(), paused)
    assert is_nil(resumed.sync_paused_at), "cleared, so a later pause is not read as this one"
  end
end
