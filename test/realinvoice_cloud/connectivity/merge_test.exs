defmodule RealinvoiceCloud.Connectivity.MergeTest do
  @moduledoc """
  The desktop app's merge tests (`core/tests/two_way_sync.rs`), replayed against
  the Elixir port. Both ends must decide every row identically, or the shops'
  databases drift apart while each believes it has converged.
  """
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Connectivity.Merge

  @till "POS-01"
  @web "WEB"

  describe "record classes" do
    test "a record of what happened is a ledger row" do
      for t <- ~w(invoices invoice_lines credit_notes credit_note_lines payments
                  stock_movements purchases purchase_lines) do
        assert Merge.class_of(t) == :ledger, "#{t} states what happened"
      end
    end

    test "a record of how things are is a catalogue row" do
      for t <- ~w(customers items price_lists item_prices quotations) do
        assert Merge.class_of(t) == :catalogue, "#{t} states how things are"
      end
    end

    test "a table this node has never heard of still syncs" do
      assert Merge.class_of("loyalty_cards") == :catalogue
    end
  end

  describe "the clock" do
    test "later beats earlier" do
      assert Merge.compare({2_000, @till}, {1_000, @till}) == :gt
    end

    test "the same millisecond is broken by node and never by chance" do
      a = {1_000, "POS-01"}
      b = {1_000, "WEB"}
      assert Merge.compare(b, a) == :gt, "WEB sorts after POS-01"
      assert Merge.compare(a, b) == :lt
    end

    test "the ordering is total" do
      stamps = [{1, "A"}, {1, "B"}, {2, "A"}, {2, "B"}]

      for {a, i} <- Enum.with_index(stamps), {b, j} <- Enum.with_index(stamps), i != j do
        refute Merge.compare(a, b) == :eq, "#{inspect(a)} vs #{inspect(b)}"
      end
    end

    test "an unstamped node loses a tie rather than winning one" do
      assert Merge.compare({1_000, "POS-01"}, {1_000, ""}) == :gt
    end

    test "node names compare byte by byte, as Rust compares strings" do
      assert Merge.compare({1, "CLOUD"}, {1, "POS-01"}) == :lt
      assert Merge.compare({1, "pos-01"}, {1, "POS-01"}) == :gt
    end
  end

  describe "nothing held yet" do
    test "anything is taken" do
      for op <- ~w(insert update delete) do
        assert Merge.decide("customers", nil, {1, @web}, op) == :accept
        assert Merge.decide("invoices", nil, {1, @web}, op) == :accept
      end
    end
  end

  describe "the ledger" do
    test "a ledger row we hold is never rewritten" do
      ours = {1_000, @till}
      theirs = {9_999, @web}
      assert Merge.decide("invoices", ours, theirs, "update") == :already_have
      assert Merge.decide("payments", ours, theirs, "insert") == :already_have
    end

    test "sync may not delete a ledger row" do
      ours = {1_000, @till}
      assert {:refuse, why} = Merge.decide("invoices", ours, {9_999, @web}, "delete")
      assert why =~ "credit note"

      for t <- ~w(payments stock_movements credit_notes purchase_lines) do
        assert {:refuse, _} = Merge.decide(t, ours, {9_999, @web}, "delete"),
               "#{t} must not be erasable by sync"
      end
    end
  end

  describe "the catalogue" do
    test "the later edit to a customer wins" do
      ours = {1_000, @till}
      assert Merge.decide("customers", ours, {2_000, @web}, "update") == :accept
      assert Merge.decide("customers", ours, {500, @web}, "update") == :keep
    end

    test "a catalogue row at the same stamp is the one we have" do
      s = {1_000, @till}
      assert Merge.decide("items", s, s, "update") == :already_have
    end

    test "a deletion can be undone by a later edit but not an earlier one" do
      tombstone = {5_000, @web}
      assert Merge.decide("customers", tombstone, {4_000, @till}, "update") == :keep
      assert Merge.decide("customers", tombstone, {6_000, @till}, "insert") == :accept
    end
  end

  test "both ends reach the same answer whatever order they see things in" do
    writes = [
      {{1_000, "POS-01"}, "a"},
      {{1_000, "WEB"}, "b"},
      {{2_000, "POS-02"}, "c"},
      {{900, "WEB"}, "d"}
    ]

    fold = fn order ->
      Enum.reduce(order, nil, fn {stamp, value}, held ->
        held_stamp = held && elem(held, 0)

        if Merge.decide("customers", held_stamp, stamp, "update") == :accept,
          do: {stamp, value},
          else: held
      end)
    end

    forward = fold.(writes)
    assert fold.(Enum.reverse(writes)) == forward

    for permutation <- permutations(writes) do
      assert fold.(permutation) == forward
    end

    assert elem(forward, 1) == "c"
  end

  defp permutations([]), do: [[]]

  defp permutations(list) do
    for x <- list, rest <- permutations(list -- [x]), do: [x | rest]
  end
end
