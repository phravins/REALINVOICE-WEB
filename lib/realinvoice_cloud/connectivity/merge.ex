defmodule RealinvoiceCloud.Connectivity.Merge do
  @moduledoc """
  The two-way merge rule, a port of the desktop app's `core/src/sync.rs`.

  Every node (each desk and this server) decides an incoming row the same way,
  so they all converge on the same data without asking each other. The rule
  must stay identical to the desktop's: `test/realinvoice_cloud/connectivity/
  merge_test.exs` replays the desktop's own test cases.

  ## Record classes

    * **Ledger** rows record something that happened (an invoice, a payment, a
      stock movement). Nobody edits one, so a ledger row already held is a
      replay, and a deletion is refused: the remedy for a wrong bill is a
      credit note, which is another ledger row.
    * **Catalogue** rows record how things are (a customer's phone, an item's
      rate). Either side edits them, and the later stamp wins. Any table not
      named as ledger is catalogue, so a table added on one side still syncs.

  ## The stamp

  `{updated_at_ms, origin_node}`, compared time first and then by node name
  (byte order, as Rust compares strings). Node names are unique, so no two
  distinct writes compare equal and every node picks the same winner.
  """

  @ledger ~w(invoices invoice_lines credit_notes credit_note_lines payments
             stock_movements purchases purchase_lines)

  @type stamp :: {integer(), String.t()}
  @type decision :: :accept | :keep | :already_have | {:refuse, String.t()}

  @doc "The tables whose rows are ledger records."
  def ledger_tables, do: @ledger

  @doc "`:ledger` or `:catalogue`."
  def class_of(table) when table in @ledger, do: :ledger
  def class_of(_table), do: :catalogue

  @doc "Compares two stamps: `:gt`, `:lt` or `:eq`."
  @spec compare(stamp(), stamp()) :: :gt | :lt | :eq
  def compare({ms_a, node_a}, {ms_b, node_b}) do
    cond do
      ms_a > ms_b -> :gt
      ms_a < ms_b -> :lt
      node_a > node_b -> :gt
      node_a < node_b -> :lt
      true -> :eq
    end
  end

  @doc """
  Decides one incoming row.

  `local` is the stamp of what we hold — the row, or its tombstone if it was
  deleted here — or `nil` when we hold nothing. `op` is `"insert"`, `"update"`
  or `"delete"`.
  """
  @spec decide(String.t(), stamp() | nil, stamp(), String.t()) :: decision()
  def decide(_table, nil, _incoming, _op), do: :accept

  def decide(table, local, incoming, op) do
    case {class_of(table), op} do
      {:ledger, "delete"} ->
        {:refuse,
         "a ledger record cannot be deleted by sync — issue a credit note or an adjustment instead"}

      {:ledger, _insert_or_update} ->
        :already_have

      {:catalogue, _op} ->
        case compare(incoming, local) do
          :gt -> :accept
          :lt -> :keep
          :eq -> :already_have
        end
    end
  end
end
