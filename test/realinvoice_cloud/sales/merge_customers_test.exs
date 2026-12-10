defmodule RealinvoiceCloud.Sales.MergeCustomersTest do
  @moduledoc """
  Merging two records of one customer: the documents move, the desks are told,
  and a desk still naming the merged-away record lands on the one kept.
  """
  use RealinvoiceCloud.DataCase, async: true

  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures

  alias RealinvoiceCloud.{Audit, Company, Repo, Sales}
  alias RealinvoiceCloud.Connectivity.{Change, Tombstone}
  alias RealinvoiceCloud.Sales.{Customer, CustomerAlias, Invoice}

  defp pair do
    kept =
      customer_fixture(%{
        name: "Kaveri Infotech LLP",
        mobile: "+91 98400 11111",
        store_node_id: "POS-01"
      })

    merged =
      customer_fixture(%{
        name: "Kaveri Infotech",
        mobile: "9840011111",
        store_node_id: "POS-02",
        address: "12 Anna Salai, Chennai",
        gstin: "33AABCV1234M1ZG"
      })

    {kept, merged}
  end

  test "customers sharing a mobile are grouped, however the number was typed" do
    {kept, merged} = pair()
    customer_fixture(%{name: "Someone else", mobile: "9000000000"})

    assert [%{mobile: "9840011111", customers: records}] = Sales.duplicate_customer_groups()
    assert Enum.map(records, & &1.customer.id) |> Enum.sort() == Enum.sort([kept.id, merged.id])
    assert Sales.duplicate_customer_count() == 1
  end

  test "merging moves the documents, fills blanks, and tells the desks" do
    {kept, merged} = pair()
    invoice = invoice_fixture(%{customer_id: merged.id, store_node_id: "POS-02"})

    assert {:ok, result} = Sales.merge_customers(owner_scope(), kept, merged)

    assert Repo.get!(Invoice, invoice.id).customer_id == kept.id
    refute Repo.get(Customer, merged.id)
    assert result.address == "12 Anna Salai, Chennai", "a blank on the kept record is filled"
    assert result.name == "Kaveri Infotech LLP", "what the kept record says is kept"

    assert Repo.get_by!(CustomerAlias, old_uid: merged.uid).customer_id == kept.id
    assert Sales.customer_for_uid(merged.uid).id == kept.id

    assert Repo.get_by(Tombstone, table_name: "customers", uid: merged.uid)
    ops = Repo.all(from c in Change, where: c.table_name == "customers", select: {c.uid, c.op})
    assert {merged.uid, "delete"} in ops
    assert {kept.uid, "upsert"} in ops

    assert Enum.any?(Audit.list_events(%{action: "customer.merge"}))
    assert Sales.duplicate_customer_groups() == []
  end

  test "only the owner merges" do
    {kept, merged} = pair()

    for role <- ~w(billing accountant purchase) do
      assert {:error, :forbidden} = Sales.merge_customers(scope_fixture(role), kept, merged)
    end

    assert Repo.get(Customer, merged.id)
  end

  test "documents in a locked period are not moved" do
    {kept, merged} = pair()
    owner = owner_scope()
    invoice_fixture(%{customer_id: merged.id, date: Date.add(Date.utc_today(), -10)})

    {:ok, _} =
      Company.update_profile(owner, %{
        legal_name: "Vaanavil Systems",
        state: "Tamil Nadu",
        gstin: "33AABCV1234M1ZG"
      })

    {:ok, _} = Company.lock_books_until(owner, Date.add(Date.utc_today(), -1))

    assert {:error, :period_locked} = Sales.merge_customers(owner, kept, merged)
    assert Repo.get(Customer, merged.id)
  end

  test "a record cannot be merged into itself" do
    {kept, _} = pair()
    assert {:error, :same_customer} = Sales.merge_customers(owner_scope(), kept, kept)
  end
end
