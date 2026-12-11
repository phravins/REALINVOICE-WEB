defmodule RealinvoiceCloud.Gst.StatesAbbreviationTest do
  @moduledoc """
  `abbreviation/1` has to cope with a column that holds either form.

  `customers.place_of_supply` is validated for length and nothing else, so it can hold
  a canonical name or an already-abbreviated code. The desk pull sends the result
  straight down the wire, and a desk's own schema has the column NOT NULL — so a nil
  here is a record the desk cannot store. Found by pointing a real desk at a real back
  office, where the row was silently dropped.
  """
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Gst.States

  test "a canonical name becomes its code" do
    assert States.abbreviation("Tamil Nadu") == "TN"
  end

  test "a code it is already in comes back unchanged" do
    assert States.abbreviation("TN") == "TN"
  end

  test "anything else is still nil" do
    assert States.abbreviation("Nowhere") == nil
    assert States.abbreviation("") == nil
    assert States.abbreviation(nil) == nil
  end
end
