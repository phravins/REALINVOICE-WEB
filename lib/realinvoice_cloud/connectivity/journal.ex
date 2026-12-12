defmodule RealinvoiceCloud.Connectivity.Journal do
  @moduledoc """
  The record of what changed, for desks to pull (`sync_changes`), and of what
  was deleted (`sync_tombstones`).

  Every write that a desk should learn about — an office edit to a customer or
  item, a desk's customer relayed to the other desks, an office cancellation of
  a desk's invoice — calls `record!/4` **inside the same transaction** as the
  write. If the write rolls back, so does its journal entry.

  ## Ordering

  `record!/4` takes a transaction-scoped advisory lock before it allocates a
  `server_seq`. Without it, a transaction that took seq 10 could commit after
  one that took 11, and a desk that had already pulled up to 11 would never see
  10. With it, sequence order is commit order. The lock is held only from the
  journal insert to the commit, so it costs a fraction of each sync write.

  ## Stamps

  An office write is stamped with this server's clock and the origin
  `"CLOUD"` (`stamp_office/1`). A desk write keeps the desk's stamp, with the
  origin always the authenticated desk's name.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Connectivity.{Change, Node, Tombstone}

  # An arbitrary constant: the key of the advisory lock that orders the journal.
  @lock_key 7_301_446_019

  @office "CLOUD"

  # The company profile is one record with no uid of its own; the journal names it
  # by this fixed one, which desks also use as the row's identity.
  @company_table "company_profile"
  @company_uid "00000000-0000-4000-8000-00000000c0de"

  @doc "The table name desks receive the company profile under."
  def company_table, do: @company_table

  @doc "The fixed uid the company profile is journalled and pulled under."
  def company_uid, do: @company_uid

  @doc "The origin name of writes made in the back office."
  def office, do: @office

  @doc "Milliseconds since the epoch, by this server's clock."
  def now_ms, do: System.system_time(:millisecond)

  @doc """
  Stamps a changeset as an office write made now.
  """
  def stamp_office(%Ecto.Changeset{} = changeset) do
    Ecto.Changeset.change(changeset, updated_at_ms: now_ms(), origin_node: @office)
  end

  @doc """
  Puts a sync stamp (`{updated_at_ms, origin_node}`) on a changeset; `nil`
  leaves it as it is.
  """
  def put_stamp(%Ecto.Changeset{} = changeset, nil), do: changeset

  def put_stamp(%Ecto.Changeset{} = changeset, {ms, origin})
      when is_integer(ms) and is_binary(origin) do
    Ecto.Changeset.change(changeset, updated_at_ms: ms, origin_node: origin)
  end

  @doc """
  Records that a row changed. Call inside the write's transaction.

  Options:

    * `:op` — `"upsert"` (default) or `"delete"`.
    * `:origin` — the `%Node{}` (or node id) that wrote it; omitted for the
      office. That desk is never sent the change back.
    * `:audience` — a `%Node{}` (or node id) to send it to that desk only;
      omitted for every desk.
  """
  def record!(table_name, uid, opts \\ []) when is_binary(table_name) and is_binary(uid) do
    lock!()

    Repo.insert!(%Change{
      table_name: table_name,
      uid: uid,
      op: Keyword.get(opts, :op, "upsert"),
      origin_node_id: node_id(Keyword.get(opts, :origin)),
      audience_node_id: node_id(Keyword.get(opts, :audience))
    })
  end

  @doc """
  Records a deletion: a tombstone carrying the deletion's stamp, and a journal
  entry so desks delete their copy. Call inside the write's transaction.

  `stamp` is `{deleted_at_ms, origin_node}`; options as for `record!/3`.
  """
  def tombstone!(table_name, uid, {deleted_at_ms, origin_node}, reason \\ nil, opts \\ []) do
    Repo.insert!(
      %Tombstone{
        table_name: table_name,
        uid: uid,
        deleted_at_ms: deleted_at_ms,
        origin_node: origin_node,
        reason: reason && String.slice(reason, 0, 255)
      },
      on_conflict: {:replace, [:deleted_at_ms, :origin_node, :reason, :updated_at]},
      conflict_target: [:table_name, :uid]
    )

    record!(table_name, uid, Keyword.put(opts, :op, "delete"))
  end

  @doc "The tombstone for a row, or nil."
  def tombstone(table_name, uid) do
    Repo.get_by(Tombstone, table_name: table_name, uid: uid)
  end

  @doc "Forgets a tombstone, when a later write brings the row back."
  def clear_tombstone!(table_name, uid) do
    Repo.delete_all(from t in Tombstone, where: t.table_name == ^table_name and t.uid == ^uid)
    :ok
  end

  @doc """
  The stamp to merge an incoming row against: the row's own, or, when the row
  was deleted here, its tombstone's. `nil` when we hold neither.
  """
  def local_stamp(_table_name, %{updated_at_ms: ms, origin_node: origin}), do: {ms, origin}

  def local_stamp(table_name, uid) when is_binary(uid) do
    case tombstone(table_name, uid) do
      %Tombstone{deleted_at_ms: ms, origin_node: origin} -> {ms, origin}
      nil -> nil
    end
  end

  def local_stamp(_table_name, nil), do: nil

  defp lock! do
    Repo.query!("SELECT pg_advisory_xact_lock($1)", [@lock_key])
    :ok
  end

  defp node_id(nil), do: nil
  defp node_id(%Node{id: id}), do: id
  defp node_id(id) when is_integer(id), do: id
end
