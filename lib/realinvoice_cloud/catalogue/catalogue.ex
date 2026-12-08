defmodule RealinvoiceCloud.Catalogue do
  @moduledoc """
  The item and service catalogue: what can be put on an invoice line.

  Items arrive from desks (keyed by their own `item_code`) or are created in the
  back office under the cloud desk. The office's own items must carry an HSN/SAC
  code, because Rule 46 requires one on every tax invoice.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.Scope
  alias RealinvoiceCloud.Audit
  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Connectivity.Journal
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales

  @doc """
  Lists catalogue items by code.

  Accepts `:q` (matched against code or description) and `:node`.
  """
  def list_items(filters \\ %{}) do
    Item
    |> filter_items(filters)
    |> order_by([i], asc: i.item_code)
    |> Repo.all()
  end

  defp filter_items(query, filters) do
    Enum.reduce(filters, query, fn
      {_key, value}, query when value in [nil, ""] ->
        query

      {key, value}, query when key in [:node, "node"] ->
        where(query, [i], i.store_node_id == ^value)

      {key, value}, query when key in [:q, "q"] ->
        pattern = "%#{escape_like(value)}%"
        where(query, [i], ilike(i.item_code, ^pattern) or ilike(i.description, ^pattern))

      _other, query ->
        query
    end)
  end

  @doc """
  One catalogue item.
  """
  def get_item!(id), do: Repo.get!(Item, id)

  @doc """
  A changeset for the item form.
  """
  def change_item(item \\ %Item{}, attrs \\ %{}), do: Item.changeset(item, attrs)

  @doc """
  Adds an item to the office's own catalogue, under the cloud desk.

  The desk id is not the caller's to choose, for the same reason as
  `create_customer/2`: an item typed here belongs to the office. Item codes are
  unique per desk, so the office's codes can never collide with a till's.
  """
  def create_item(%Scope{} = scope, attrs) do
    attrs =
      attrs
      |> Sales.office_attrs()
      |> Map.put("store_node_id", Sales.cloud_desk())

    with :ok <- Permissions.authorize(scope, :manage_catalogue) do
      Repo.transact(fn ->
        with {:ok, item} <-
               %Item{}
               |> Item.changeset(attrs)
               |> require_hsn()
               |> Journal.stamp_office()
               |> Repo.insert() do
          Audit.record!(scope, "item.create", item, summary: "Added item #{item.item_code}")
          Journal.record!("items", item.uid)
          {:ok, item}
        end
      end)
    end
  end

  # Rule 46 requires the HSN/SAC on a tax invoice, so the office cannot add an
  # item it would then be unable to bill lawfully. A desk's items are the
  # desk's, and are not held to it here.
  defp require_hsn(%Ecto.Changeset{} = changeset) do
    if Ecto.Changeset.get_field(changeset, :store_node_id) == Sales.cloud_desk() do
      Ecto.Changeset.validate_required(changeset, [:hsn_sac],
        message: "is required on a tax invoice"
      )
    else
      changeset
    end
  end

  @doc """
  Corrects an item. A desk-owned item can be corrected too; the edit is
  journaled for the desks and the later stamp wins (`owned_by_desk?/1`). The
  desk id never changes, and a
  line already invoiced keeps the rate it was charged at — lines copy the rate.
  """
  def update_item(%Scope{} = scope, %Item{} = item, attrs) do
    attrs =
      attrs
      |> Sales.office_attrs()
      |> Map.delete("store_node_id")

    with :ok <- Permissions.authorize(scope, :manage_catalogue) do
      changeset = item |> Item.changeset(attrs) |> require_hsn()

      Repo.transact(fn ->
        with {:ok, saved} <- changeset |> Journal.stamp_office() |> Repo.update() do
          Audit.record!(scope, "item.update", saved,
            summary: "Edited item #{saved.item_code}",
            changes: Audit.diff(changeset)
          )

          Journal.record!("items", saved.uid)

          {:ok, saved}
        end
      end)
    end
  end

  @doc """
  Deletes an item no document uses. Owner only; invoice, credit-note and
  purchase lines keep their items.
  """
  def delete_item(%Scope{} = scope, %Item{} = item) do
    with :ok <- Permissions.authorize(scope, :delete_records) do
      Repo.transact(fn ->
        with {:ok, deleted} <-
               item
               |> Ecto.Changeset.change()
               |> Ecto.Changeset.foreign_key_constraint(:id, name: :invoice_lines_item_id_fkey)
               |> Ecto.Changeset.foreign_key_constraint(:id,
                 name: :credit_note_lines_item_id_fkey
               )
               |> Repo.delete(stale_error_field: :id) do
          Audit.record!(scope, "item.delete", deleted,
            summary: "Deleted item #{deleted.item_code}"
          )

          Journal.tombstone!(
            "items",
            deleted.uid,
            {Journal.now_ms(), Journal.office()},
            "deleted in the office"
          )

          {:ok, deleted}
        end
      end)
    end
  end

  def delete_item(scope, id), do: delete_by_id(Item, id, &delete_item(scope, &1))

  @doc """
  Inserts a catalogue item, or updates the one already stored under this client id.
  """
  def upsert_item(item, attrs, stamp \\ nil)

  def upsert_item(nil, attrs, stamp),
    do: %Item{} |> Item.changeset(attrs) |> Journal.put_stamp(stamp) |> Repo.insert()

  def upsert_item(%Item{} = item, attrs, stamp),
    do: item |> Item.changeset(attrs) |> Journal.put_stamp(stamp) |> Repo.update()

  @doc """
  Inserts a catalogue item, raising on invalid data.
  """
  def create_item!(attrs) do
    %Item{} |> Item.changeset(attrs) |> Repo.insert!()
  end

  defp delete_by_id(schema, id, delete) do
    case Repo.get(schema, id) do
      nil -> {:error, :not_found}
      record -> delete.(record)
    end
  end

  defp escape_like(value) do
    value
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end
end
