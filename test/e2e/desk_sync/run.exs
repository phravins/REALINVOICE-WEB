# The desk-sync check: two real billing desks (the desktop app's own sync core,
# built from ./desk) against this server, running. See README.md.
#
#     mix run test/e2e/desk_sync/run.exs
#
# Every result is read from both databases, not from a response. Exits 1 if any
# check fails. Names, mobiles and item codes are new on every run, so it can be
# run again on the same database.
defmodule DeskSyncCheck do
  import Ecto.Query

  alias RealinvoiceCloud.{Accounts, Catalogue, Company, Repo, Sales}
  alias RealinvoiceCloud.Connectivity.Nodes
  alias RealinvoiceCloud.Sales.{Customer, Invoice, Receipt, ReceiptAllocation, Receipts}

  @root Path.dirname(__ENV__.file)
  # Check-digit valid, as every office GSTIN must be.
  @gstin "29AABCO1234F1ZR"

  def run do
    # The dev server's query log would bury the results.
    Logger.configure(level: :warning)

    run_id = Integer.to_string(System.unique_integer([:positive]) |> rem(100_000))
    dir = Path.join(System.tmp_dir!(), "desk-sync-#{run_id}")
    File.mkdir_p!(dir)

    owner = Repo.one!(from u in Accounts.User, where: u.role == "owner", limit: 1)
    scope = Accounts.Scope.for_user(owner)

    a = register(scope, "E2E-#{run_id}-A", "A", dir)
    b = register(scope, "E2E-#{run_id}-B", "B", dir)
    m1 = mobile()
    m2 = mobile()
    code = "E2E-#{run_id}-CAT6"
    IO.puts("desks #{a.name} and #{b.name}, item #{code}")

    payments(scope, a, b, m1, code)
    profile(scope, a, b)
    hsn_and_address(scope, a, b, m1, code)
    office_documents(scope, a, b, m1, code)
    merge(scope, a, b, m2)

    failures = Process.get(:failures, [])
    IO.puts("\n#{Process.get(:passes, 0)} passed, #{length(failures)} failed")
    if failures != [], do: System.halt(1)
  end

  # A — money taken at a desk becomes a receipt here, once.
  defp payments(scope, a, b, m1, code) do
    section("A. a payment taken at a desk")
    step(a, "cust", [m1, "Anand Electricals", "14 Market Road, Hubballi"])
    step(a, "item", [code, "8544", "1000"])
    billed = step(a, "bill", [m1, code])["billed"]
    check("the desk bills under its own series", billed["invoice_no"] =~ ~r/^RI-A-/, billed)
    step(a, "pay", ["500"])

    invoice = office_invoice(a, billed["invoice_no"])
    check("the bill arrives", invoice != nil, billed)
    check("its outstanding counts the money", money(outstanding(invoice), "680"))

    receipts = receipts_from(a)

    check(
      "the payment is one receipt, allocated to the bill",
      match?([{_, "500.00", id}] when id == invoice.id, receipts),
      receipts
    )

    check("the desk agrees", due(a, billed["invoice_no"]) == 680.0)

    step(a, "resend", [])
    step(a, "sync", [])
    check("a resent batch posts nothing twice", length(receipts_from(a)) == 1, receipts_from(a))
    check("and the outstanding stands", money(outstanding(invoice), "680"))

    step(b, "sync", [])
    paid = step(b, "bill-paid", [m1, code, "1180"])["billed"]
    paid_invoice = office_invoice(b, paid["invoice_no"])

    check(
      "a bill paid in the same batch is one receipt and owes nothing",
      match?([{_, "1180.00", _}], receipts_from(b)) and money(outstanding(paid_invoice), "0"),
      receipts_from(b)
    )

    check(
      "the office cannot cancel a bill the desk was paid against",
      Sales.cancel_invoice(scope, Sales.get_invoice!(invoice.id), "check") ==
        {:error, :has_receipts}
    )
  end

  # B — the business profile every desk prints as the supplier.
  defp profile(scope, a, b) do
    section("B. the company profile")
    save_profile(scope, "Osai Networks Pvt Ltd")
    step(a, "sync", [])
    step(b, "sync", [])

    for desk <- [a, b] do
      held = held(desk)["profile"]

      check(
        "#{desk.name} prints the office's profile, state as its code",
        match?(
          [%{"legal_name" => "Osai Networks Pvt Ltd", "gstin" => @gstin, "state" => "KA"}],
          held
        ),
        held
      )
    end

    save_profile(scope, "Osai Networks India Pvt Ltd")
    step(a, "sync", [])

    check(
      "a later save replaces it",
      match?([%{"legal_name" => "Osai Networks India Pvt Ltd"}], held(a)["profile"]),
      held(a)["profile"]
    )
  end

  # C and D — HSN codes and billing addresses, both ways.
  defp hsn_and_address(scope, a, b, m1, code) do
    section("C/D. HSN codes and billing addresses")
    held_b = held(b)

    check(
      "the other desk received the customer's address",
      customer(held_b, m1)["address"] == "14 Market Road, Hubballi",
      customer(held_b, m1)
    )

    check("and the item's HSN", item(held_b, code)["hsn_sac"] == "8544", item(held_b, code))

    line_hsn =
      Repo.all(
        from l in RealinvoiceCloud.Sales.InvoiceLine,
          join: i in Invoice,
          on: i.id == l.invoice_id,
          where: i.store_node_id == ^a.name,
          select: l.hsn_sac
      )

    check("the office keeps the HSN each line was billed under", "8544" in line_hsn, line_hsn)

    item = Repo.get_by!(Catalogue.Item, item_code: code)
    {:ok, _} = Catalogue.update_item(scope, item, %{"hsn_sac" => "854449"})
    office_customer = Repo.get_by!(Customer, mobile: m1)
    new_address = "Shop 3, New Market Road, Hubballi 580020"
    {:ok, _} = Sales.update_customer(scope, office_customer, %{"address" => new_address})
    step(a, "sync", [])
    step(b, "sync", [])

    for desk <- [a, b] do
      held = held(desk)
      check("#{desk.name} takes the office's HSN", item(held, code)["hsn_sac"] == "854449")

      check(
        "#{desk.name} takes the office's address",
        customer(held, m1)["address"] == new_address
      )
    end

    step(b, "edit-cust", [m1, "Anand Electricals & Co"])
    step(a, "sync", [])
    office_customer = Repo.get_by!(Customer, mobile: m1)

    check(
      "a desk edit that sends no address keeps the one on file",
      office_customer.name == "Anand Electricals & Co" and office_customer.address == new_address,
      Map.take(office_customer, [:name, :address])
    )

    check(
      "and the other desk agrees",
      customer(held(a), m1)["address"] == new_address and
        customer(held(a), m1)["name"] == "Anand Electricals & Co",
      customer(held(a), m1)
    )
  end

  # E — what the office does with documents.
  defp office_documents(scope, a, b, m1, code) do
    section("E. office invoices and cancellations")
    item = Repo.get_by!(Catalogue.Item, item_code: code)
    customer = Repo.get_by!(Customer, mobile: m1)

    {:ok, office} =
      Sales.create_manual_invoice(scope, %{
        "date" => Date.utc_today(),
        "payment_type" => "Credit",
        "customer_id" => customer.id,
        "lines" => [
          %{"item_id" => item.id, "qty" => "1", "rate" => "1000.00", "tax_rate" => "18"}
        ]
      })

    unpaid = step(a, "bill", [m1, code])["billed"]
    invoice = office_invoice(a, unpaid["invoice_no"])
    {:ok, _} = Sales.cancel_invoice(scope, Sales.get_invoice!(invoice.id), "Wrong customer")
    step(a, "sync", [])
    step(b, "sync", [])

    for desk <- [a, b] do
      numbers = Enum.map(held(desk)["invoices"], & &1["invoice_no"])
      check("#{desk.name} is never sent the office's invoice", office.invoice_no not in numbers)
    end

    cancelled = Enum.find(held(a)["invoices"], &(&1["invoice_no"] == unpaid["invoice_no"]))

    check(
      "the office's cancellation reaches the desk, and nothing is owed",
      cancelled["cancelled_at"] != nil and cancelled["amount_due"] == 0.0,
      cancelled
    )
  end

  # E — one person saved at both desks under one mobile, merged by the owner.
  defp merge(scope, a, b, m2) do
    section("E. merging a customer saved at both desks")
    step(a, "cust", [m2, "Shared Shopper (A)"])
    step(b, "cust", [m2, "Shared Shopper (B)"])
    step(a, "sync", [])
    before = for desk <- [a, b], into: %{}, do: {desk.name, customer(held(desk), m2)}

    kept = Repo.get_by!(Customer, mobile: m2, store_node_id: a.name)
    away = Repo.get_by!(Customer, mobile: m2, store_node_id: b.name)
    {:ok, kept} = Sales.merge_customers(scope, kept, away)
    step(a, "sync", [])
    step(b, "sync", [])

    for desk <- [a, b] do
      held = held(desk)
      now = customer(held, m2)
      live = Enum.filter(held["customers"], &(&1["mobile"] == m2))
      tombstoned = Enum.map(held["tombstones"], & &1["uid"])

      check(
        "#{desk.name} keeps one customer, on the same row, under the kept name",
        length(live) == 1 and now["id"] == before[desk.name]["id"] and now["name"] == kept.name,
        %{before: before[desk.name], now: live}
      )

      check("#{desk.name} has no tombstone beside the live row", now["uid"] not in tombstoned)
    end
  end

  ## Desks

  defp register(scope, name, series, dir) do
    {:ok, node, credentials} = Nodes.register_node(scope, %{name: name})
    check("#{name} is registered to sign its requests", node.signing_mode == "signed")

    %{
      name: name,
      series: series,
      db: Path.join(dir, "#{name}.db"),
      token: credentials.token,
      secret: credentials.signing_secret
    }
  end

  # One harness step. Credentials go through the environment, never the command line.
  defp step(desk, step, args) do
    env = [
      {"E2E_ENDPOINT", System.get_env("E2E_ENDPOINT", "http://localhost:4000/api/sync/v2")},
      {"E2E_TOKEN", desk.token},
      {"E2E_SECRET", desk.secret},
      {"E2E_SERIES", desk.series}
    ]

    case System.cmd(binary(), [desk.db, desk.name, step | args], env: env, stderr_to_stdout: true) do
      {out, 0} ->
        result = out |> String.split("\n", trim: true) |> List.last() |> Jason.decode!()

        if status = result["status"] do
          check(
            "#{desk.name} #{step}: synced, nothing left over",
            status["error"] == nil and status["pending"] == 0 and not status["token_rejected"] and
              status["pull_refused"] == 0 and status["pull_deferred"] == 0,
            status
          )
        end

        result

      {out, code} ->
        raise "#{desk.name} #{step} exited #{code}:\n#{out}"
    end
  end

  defp held(desk), do: step(desk, "check", [])

  defp binary do
    System.get_env("E2E_DESK_BIN", Path.join(@root, "desk/target/debug/desk-sync-desk"))
  end

  defp customer(held, mobile), do: Enum.find(held["customers"], &(&1["mobile"] == mobile))
  defp item(held, code), do: Enum.find(held["items"], &(&1["item_code"] == code))

  defp due(desk, invoice_no) do
    Enum.find(held(desk)["invoices"], &(&1["invoice_no"] == invoice_no))["amount_due"]
  end

  ## This end

  defp office_invoice(desk, invoice_no),
    do: Repo.get_by(Invoice, store_node_id: desk.name, invoice_no: invoice_no)

  defp outstanding(%Invoice{id: id}), do: Receipts.outstanding(Sales.get_invoice!(id))

  defp receipts_from(desk) do
    Repo.all(
      from r in Receipt,
        join: a in ReceiptAllocation,
        on: a.receipt_id == r.id,
        where: r.created_by == ^desk.name,
        select: {r.number, type(r.amount, :string), a.invoice_id}
    )
  end

  defp save_profile(scope, legal_name) do
    {:ok, _} =
      Company.update_profile(scope, %{
        "legal_name" => legal_name,
        "gstin" => @gstin,
        "state" => "Karnataka",
        "address" => "2nd Floor, 88 Residency Road, Bengaluru"
      })
  end

  ## Reporting

  defp mobile,
    do: "9" <> String.pad_leading(Integer.to_string(:rand.uniform(999_999_999)), 9, "0")

  defp money(%Decimal{} = value, expected), do: Decimal.equal?(value, Decimal.new(expected))

  defp section(title), do: IO.puts("\n#{title}")

  defp check(label, ok?, detail \\ nil) do
    if ok? do
      Process.put(:passes, Process.get(:passes, 0) + 1)
      IO.puts("  PASS #{label}")
    else
      Process.put(:failures, [label | Process.get(:failures, [])])
      IO.puts("  FAIL #{label}" <> if(detail, do: "\n       #{inspect(detail)}", else: ""))
    end
  end
end

DeskSyncCheck.run()
