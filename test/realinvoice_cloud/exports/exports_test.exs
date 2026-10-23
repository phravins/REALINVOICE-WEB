defmodule RealinvoiceCloud.ExportsTest do
  use RealinvoiceCloud.DataCase, async: false

  import RealinvoiceCloud.BillingFixtures
  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Exports.Backup
  alias RealinvoiceCloud.Exports.Csv
  alias RealinvoiceCloud.Exports.Registers
  alias RealinvoiceCloud.Gst.Position

  setup do
    today = Date.utc_today()
    customer = customer_fixture(%{name: "=HYPERLINK(\"http://evil\")"})
    invoice_fixture(%{customer_id: customer.id, date: today})
    bill_fixture()
    %{from: Date.beginning_of_month(today), to: today}
  end

  test "every register exports as CSV", %{from: from, to: to} do
    for {key, _label} <- Registers.registers() do
      csv = Registers.csv(key, from, to)
      assert String.starts_with?(csv, "﻿")
      assert csv =~ "\r\n"
    end
  end

  test "a text cell that looks like a formula is neutralised", %{from: from, to: to} do
    csv = Registers.csv("sales", from, to)
    assert csv =~ ~s|"'=HYPERLINK(""http://evil"")"|
    refute csv =~ ",=HYPERLINK"
  end

  test "negative amounts stay numbers, not escaped text" do
    csv = Csv.encode(%{columns: [{"Amount", :money}], rows: [[Decimal.new("-12.50")]]})
    assert csv =~ "\r\n-12.50\r\n"
  end

  test "the ZIP holds every register and the GSTR-1 sections", %{from: from, to: to} do
    {:ok, files} = :zip.unzip(Registers.zip(from, to), [:memory])
    names = Enum.map(files, fn {name, _} -> to_string(name) end)

    for {key, _} <- Registers.registers(),
        do: assert(Enum.any?(names, &String.starts_with?(&1, key)))

    assert Enum.any?(names, &String.starts_with?(&1, "gstr1/b2b"))
  end

  test "GST position: sales GST less purchase credit", %{from: from, to: to} do
    %{total: total} = Position.monthly(from, to)

    # Invoice: 97,000 at 18% = 17,460. Bill: 1,000 at 18% = 180.
    assert Decimal.equal?(total.output.total, Decimal.new("17460.00"))
    assert Decimal.equal?(total.input.total, Decimal.new("180.00"))
    assert Decimal.equal?(total.payable, Decimal.new("17280.00"))
  end

  test "the backup never contains password hashes or desk credentials" do
    staff = RealinvoiceCloud.AccountsFixtures.staff_user_fixture()
    {node, credentials} = signed_node()

    {zip, filename} = Backup.build()
    assert filename =~ ".zip"
    {:ok, files} = :zip.unzip(zip, [:memory])
    contents = Map.new(files, fn {name, data} -> {to_string(name), data} end)

    users = contents["data/users.csv"]
    assert users =~ staff.email
    refute users =~ "hashed_password"
    refute users =~ staff.hashed_password

    nodes = contents["data/nodes.csv"]
    assert nodes =~ node.name
    refute nodes =~ "token_hash"
    refute nodes =~ "signing_secret"
    refute nodes =~ credentials.token
    refute Map.has_key?(contents, "data/users_tokens.csv")
  end
end
