defmodule RealinvoiceCloudWeb.SyncV2Test do
  @moduledoc """
  Two-way sync in the desktop app's own format: a desk's change queue pushed
  up, the shared catalogue pulled down by the other desks.
  """
  use RealinvoiceCloudWeb.ConnCase, async: true

  import Ecto.Query
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.BillingFixtures
  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Catalogue
  alias RealinvoiceCloud.Company
  alias RealinvoiceCloud.Catalogue.Item
  alias RealinvoiceCloud.Connectivity.{InboxRow, Journal}
  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.{CreditNote, Customer, Invoice, InvoiceLine}

  setup do
    {till, till_token} = node_with_token(%{name: "POS-01"})
    {other, other_token} = node_with_token(%{name: "POS-02"})
    %{till: till, till_token: till_token, other: other, other_token: other_token}
  end

  defp api(token) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  defp push_rows(token, rows, extra \\ %{}) do
    body =
      Map.merge(
        %{"node_id" => "POS-01", "sent_at" => "2026-12-08T10:15:00+05:30", "rows" => rows},
        extra
      )

    api(token) |> post(~p"/api/sync/v2", body) |> json_response(200)
  end

  defp pull(token, cursor \\ 0) do
    api(token)
    |> post(~p"/api/sync/v2/pull", %{"node_id" => "x", "cursor" => cursor})
    |> json_response(200)
  end

  defp row(queue_id, table, row_id, payload, op \\ "insert") do
    %{
      "id" => queue_id,
      "table_name" => table,
      "row_id" => row_id,
      "op" => op,
      "recorded_at" => "2026-12-08 10:14:58",
      "payload" => Map.put(payload, "id", row_id)
    }
  end

  defp customer_payload(overrides \\ %{}) do
    Map.merge(
      %{
        "uid" => Ecto.UUID.generate(),
        "name" => "Sri Balaji Traders",
        "mobile" => "9840012345",
        "gstin" => nil,
        "place_of_supply" => "KA",
        "credit_limit" => 5000.0
      },
      overrides
    )
  end

  defp item_payload(overrides \\ %{}) do
    Map.merge(
      %{
        "uid" => Ecto.UUID.generate(),
        "item_code" => "CBL-CAT6",
        "description" => "Cat6 cable, 305m",
        "rate" => 8500.0,
        "tax_rate" => 18.0,
        "uom" => "BOX",
        "barcode" => "8901234567890"
      },
      overrides
    )
  end

  defp invoice_payload(overrides) do
    Map.merge(
      %{
        "uid" => Ecto.UUID.generate(),
        "invoice_no" => "INV-2026-0001",
        "date" => "2026-12-08",
        "customer_id" => 7,
        "pre_discount_subtotal" => 17_000.0,
        "discount_amount" => 0.0,
        "subtotal" => 17_000.0,
        "cgst" => 1530.0,
        "sgst" => 1530.0,
        "igst" => 0.0,
        "grand_total" => 20_060.0,
        "payment_type" => "credit",
        "amount_paid" => 0.0,
        "amount_due" => 20_060.0,
        "created_by_user_id" => 1
      },
      overrides
    )
  end

  # An invoice of one undiscounted 8,500 line at 18%.
  defp one_line_invoice do
    invoice_payload(%{
      "pre_discount_subtotal" => 8500.0,
      "subtotal" => 8500.0,
      "cgst" => 765.0,
      "sgst" => 765.0,
      "grand_total" => 10_030.0,
      "amount_due" => 10_030.0
    })
  end

  defp line_payload(overrides) do
    Map.merge(
      %{
        "uid" => Ecto.UUID.generate(),
        "invoice_id" => 30,
        "item_id" => 3,
        "qty" => 1.0,
        "rate" => 8500.0,
        "tax_rate" => 18.0,
        "line_total" => 8500.0,
        "discount_type" => "none",
        "discount_value" => 0.0,
        "discount_amount" => 0.0,
        "invoice_discount_share" => 0.0,
        "taxable_value" => 8500.0
      },
      overrides
    )
  end

  defp statuses(response), do: Enum.map(response["results"], & &1["status"])

  describe "customers and items (the shared catalogue)" do
    test "a desk's customer is stored under that desk and reaches the other desk", ctx do
      payload = customer_payload()
      response = push_rows(ctx.till_token, [row(1, "customers", 7, payload)])
      assert statuses(response) == ["applied"]

      customer = Repo.get_by!(Customer, uid: payload["uid"])
      assert customer.name == "Sri Balaji Traders"
      assert customer.place_of_supply == "Karnataka"
      assert customer.store_node_id == "POS-01"
      assert customer.node_id == ctx.till.id
      assert customer.origin_node == "POS-01"
      assert Decimal.equal?(customer.credit_limit, 5000)

      %{"rows" => rows} = pull(ctx.other_token)
      assert [%{"table_name" => "customers", "uid" => uid, "payload" => p} = pulled] = rows
      assert uid == payload["uid"]
      assert pulled["origin_node"] == "POS-01"
      assert pulled["op"] == "update"
      assert p["place_of_supply"] == "KA"
      assert p["mobile"] == "9840012345"
      assert p["credit_limit"] == 5000.0
    end

    test "a desk's billing address is kept, and an edit that leaves it out keeps it", ctx do
      payload = customer_payload(%{"address" => "4 Anna Salai\nChennai 600002"})
      push_rows(ctx.till_token, [row(1, "customers", 7, payload)])
      assert Repo.get_by!(Customer, uid: payload["uid"]).address == "4 Anna Salai\nChennai 600002"

      push_rows(ctx.till_token, [
        Map.put(
          row(
            2,
            "customers",
            7,
            Map.delete(Map.put(payload, "name", "Renamed"), "address"),
            "update"
          ),
          "updated_at_ms",
          Journal.now_ms() + 1
        )
      ])

      stored = Repo.get_by!(Customer, uid: payload["uid"])
      assert stored.name == "Renamed"
      assert stored.address == "4 Anna Salai\nChennai 600002"
    end

    test "a desk is never sent its own change back", ctx do
      push_rows(ctx.till_token, [row(1, "customers", 7, customer_payload())])
      assert pull(ctx.till_token)["rows"] == []
    end

    test "the origin is the authenticated desk, whatever the body claims", ctx do
      payload = customer_payload(%{"origin_node" => "ZZZ", "node_id" => ctx.other.id})

      push_rows(
        ctx.till_token,
        [Map.put(row(1, "customers", 7, payload), "origin_node", "ZZZ")],
        %{
          "node_id" => "POS-02"
        }
      )

      customer = Repo.get_by!(Customer, uid: payload["uid"])
      assert customer.origin_node == "POS-01"
      assert customer.node_id == ctx.till.id
    end

    test "a retried batch changes nothing", ctx do
      batch = [row(1, "customers", 7, customer_payload()), row(2, "items", 3, item_payload())]
      assert statuses(push_rows(ctx.till_token, batch)) == ["applied", "applied"]
      assert statuses(push_rows(ctx.till_token, batch)) == ["duplicate", "duplicate"]
      assert Repo.aggregate(Customer, :count) == 1
      assert Repo.aggregate(Item, :count) == 1
    end

    test "the later edit wins and an earlier one is kept out", ctx do
      payload = customer_payload()
      now = Journal.now_ms()
      push_rows(ctx.till_token, [Map.put(row(1, "customers", 7, payload), "updated_at_ms", now)])

      newer = payload |> Map.put("mobile", "9000000001")
      older = payload |> Map.put("mobile", "9000000002")

      response =
        push_rows(ctx.other_token, [
          Map.put(row(1, "customers", 44, newer, "update"), "updated_at_ms", now + 10),
          Map.put(row(2, "customers", 44, older, "update"), "updated_at_ms", now - 10)
        ])

      assert statuses(response) == ["applied", "kept"]
      customer = Repo.get_by!(Customer, uid: payload["uid"])
      assert customer.mobile == "9000000001"
      # Edited at another desk, still the first desk's record.
      assert customer.node_id == ctx.till.id
    end

    test "a stamp from the future is held to the server's clock", ctx do
      payload = customer_payload()
      far = Journal.now_ms() + 365 * 24 * 3600 * 1000
      push_rows(ctx.till_token, [Map.put(row(1, "customers", 7, payload), "updated_at_ms", far)])

      customer = Repo.get_by!(Customer, uid: payload["uid"])
      assert customer.updated_at_ms < far
      assert customer.updated_at_ms <= Journal.now_ms() + 5 * 60_000
    end

    test "an item keeps fields the desk does not send", ctx do
      payload = item_payload()
      push_rows(ctx.till_token, [row(1, "items", 3, payload)])
      item = Repo.get_by!(Item, uid: payload["uid"])
      item |> Ecto.Changeset.change(hsn_sac: "8544") |> Repo.update!()

      push_rows(ctx.till_token, [
        Map.put(
          row(2, "items", 3, Map.put(payload, "rate", 9000.0), "update"),
          "updated_at_ms",
          Journal.now_ms() + 1
        )
      ])

      item = Repo.get_by!(Item, uid: payload["uid"])
      assert Decimal.equal?(item.rate, 9000)
      assert item.hsn_sac == "8544"
      assert item.barcode == "8901234567890"
    end

    test "a deletion travels and a stale copy cannot bring it back", ctx do
      payload = customer_payload()
      now = Journal.now_ms()

      push_rows(ctx.till_token, [
        Map.put(row(1, "customers", 7, payload), "updated_at_ms", now - 1000)
      ])

      response =
        push_rows(ctx.till_token, [
          Map.put(row(2, "customers", 7, payload, "delete"), "updated_at_ms", now)
        ])

      assert statuses(response) == ["applied"]
      refute Repo.get_by(Customer, uid: payload["uid"])

      # POS-02 was offline and pushes its old copy.
      response =
        push_rows(ctx.other_token, [
          Map.put(row(1, "customers", 12, payload, "update"), "updated_at_ms", now - 500)
        ])

      assert statuses(response) == ["kept"]
      refute Repo.get_by(Customer, uid: payload["uid"])

      %{"rows" => rows} = pull(ctx.other_token)
      assert [%{"op" => "delete", "uid" => uid}] = rows
      assert uid == payload["uid"]
    end

    test "a customer with invoices is not deleted by sync", ctx do
      customer = customer_fixture()
      invoice_fixture(%{customer_id: customer.id})

      response =
        push_rows(ctx.till_token, [
          Map.put(
            row(1, "customers", 7, %{"uid" => customer.uid}, "delete"),
            "updated_at_ms",
            Journal.now_ms()
          )
        ])

      assert [%{"status" => "refused", "detail" => detail}] = response["results"]
      assert detail =~ "documents"
      assert Repo.get(Customer, customer.id)
    end

    test "malformed rows are refused one by one", ctx do
      response =
        push_rows(ctx.till_token, [
          %{
            "id" => 1,
            "table_name" => "users",
            "row_id" => 1,
            "op" => "insert",
            "payload" => %{}
          },
          %{
            "id" => 2,
            "table_name" => "customers",
            "row_id" => 1,
            "op" => "drop",
            "payload" => %{}
          },
          "nonsense",
          row(4, "customers", 7, customer_payload(%{"name" => ""}))
        ])

      assert statuses(response) == ["refused", "refused", "refused", "refused"]
    end

    test "a batch that is not a batch is a 422", ctx do
      conn = api(ctx.till_token) |> post(~p"/api/sync/v2", %{"rows" => "x"})
      assert json_response(conn, 422)["error"] == "invalid_batch"
    end
  end

  describe "invoices" do
    setup ctx do
      push_rows(ctx.till_token, [
        row(1, "customers", 7, customer_payload()),
        row(2, "items", 3, item_payload()),
        row(3, "items", 4, item_payload(%{"item_code" => "RJ45", "rate" => 50.0}))
      ])

      :ok
    end

    test "an invoice split across two batches is stored once, whole", ctx do
      header = invoice_payload(%{})
      l1 = line_payload(%{"qty" => 2.0, "line_total" => 17_000.0, "taxable_value" => 17_000.0})

      response = push_rows(ctx.till_token, [row(10, "invoices", 30, header)])
      assert statuses(response) == ["pending"]
      refute Repo.get_by(Invoice, uid: header["uid"])

      response = push_rows(ctx.till_token, [row(11, "invoice_lines", 90, l1)])
      assert statuses(response) == ["applied"]

      invoice = Repo.get_by!(Invoice, uid: header["uid"]) |> Repo.preload([:lines, :customer])
      assert invoice.invoice_no == "INV-2026-0001"
      assert invoice.store_node_id == "POS-01"
      assert invoice.payment_type == "Credit"
      assert invoice.customer.name == "Sri Balaji Traders"
      assert Decimal.equal?(invoice.cgst, 1530)
      assert Decimal.equal?(invoice.grand_total, 20_060)
      assert [line] = invoice.lines
      assert line.uid == l1["uid"]
      assert line.origin_node == "POS-01"
      assert Decimal.equal?(line.line_total, 17_000)

      assert Repo.all(from i in InboxRow, select: i.status) |> Enum.frequencies() ==
               %{"applied" => 5}

      # A replay of both is harmless.
      push_rows(ctx.till_token, [
        row(12, "invoices", 30, header),
        row(13, "invoice_lines", 90, l1)
      ])

      assert Repo.aggregate(Invoice, :count) == 1
    end

    test "a desk's HSN codes are kept, on the item and on the line it billed", ctx do
      item = item_payload(%{"item_code" => "CBL-CAT7", "barcode" => nil, "hsn_sac" => "8544 49"})
      push_rows(ctx.till_token, [row(5, "items", 5, item)])
      assert Repo.get_by!(Item, uid: item["uid"]).hsn_sac == "854449"

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, one_line_invoice()),
        row(11, "invoice_lines", 90, line_payload(%{"hsn_sac" => "85444999"}))
      ])

      [stored] = Repo.all(InvoiceLine)
      assert stored.hsn_sac == "85444999"
    end

    test "a desk's terms, reference, notes and reverse charge are kept", ctx do
      header =
        Map.merge(one_line_invoice(), %{
          "due_date" => "2027-01-07",
          "reference_no" => "  PO-4471 ",
          "notes" => "Deliver to the side gate.",
          "reverse_charge" => true
        })

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      invoice = Repo.get_by!(Invoice, uid: header["uid"])
      assert invoice.due_date == ~D[2027-01-07]
      assert invoice.reference_no == "PO-4471"
      assert invoice.notes == "Deliver to the side gate."
      assert invoice.reverse_charge
    end

    test "an older desk that sends no terms leaves them empty", ctx do
      header = one_line_invoice()

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      invoice = Repo.get_by!(Invoice, uid: header["uid"])
      assert invoice.due_date == nil
      assert invoice.reference_no == nil
      assert invoice.notes == nil
      refute invoice.reverse_charge
    end

    test "a line from a desk that sends no code takes the item's", ctx do
      item = Repo.one!(from i in Item, where: i.item_code == "CBL-CAT6")
      item |> Ecto.Changeset.change(hsn_sac: "8544") |> Repo.update!()

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, one_line_invoice()),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      [stored] = Repo.all(InvoiceLine)
      assert stored.hsn_sac == "8544"
    end

    test "a code that is not one is dropped, not a reason to refuse the bill", ctx do
      push_rows(ctx.till_token, [
        row(10, "invoices", 30, one_line_invoice()),
        row(11, "invoice_lines", 90, line_payload(%{"hsn_sac" => "85A4"}))
      ])

      [stored] = Repo.all(InvoiceLine)
      assert stored.hsn_sac == nil
    end

    test "a discounted line is stored at its taxable value", ctx do
      header =
        invoice_payload(%{
          "subtotal" => 7650.0,
          "cgst" => 688.5,
          "sgst" => 688.5,
          "grand_total" => 9027.0
        })

      line =
        line_payload(%{
          "line_total" => 8500.0,
          "discount_type" => "percentage",
          "discount_value" => 10.0,
          "discount_amount" => 850.0,
          "taxable_value" => 7650.0
        })

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line)
      ])

      [stored] = Repo.all(InvoiceLine)
      assert Decimal.equal?(stored.line_total, 7650)
      assert Decimal.equal?(stored.discount, 10)
    end

    test "an invoice waits while a line is still missing", ctx do
      header = invoice_payload(%{"subtotal" => 8550.0})
      l1 = line_payload(%{})

      response =
        push_rows(ctx.till_token, [
          row(10, "invoices", 30, header),
          row(11, "invoice_lines", 90, l1)
        ])

      assert statuses(response) == ["pending", "pending"]

      l2 =
        line_payload(%{
          "item_id" => 4,
          "rate" => 50.0,
          "line_total" => 50.0,
          "taxable_value" => 50.0
        })

      assert statuses(push_rows(ctx.till_token, [row(12, "invoice_lines", 91, l2)])) == [
               "applied"
             ]

      assert Repo.get_by!(Invoice, uid: header["uid"])
             |> Repo.preload(:lines)
             |> Map.get(:lines)
             |> length() == 2
    end

    test "a line naming an item this server has not seen keeps the invoice pending", ctx do
      header = invoice_payload(%{"subtotal" => 8500.0})
      line = line_payload(%{"item_id" => 999})

      response =
        push_rows(ctx.till_token, [
          row(10, "invoices", 30, header),
          row(11, "invoice_lines", 90, line)
        ])

      assert statuses(response) == ["pending", "pending"]
      header_row = Repo.get_by!(InboxRow, queue_id: 10)
      assert header_row.detail =~ "item"
      refute Repo.get_by(Invoice, uid: header["uid"])
    end

    test "a parent named by uid is found even when the desk never pushed it", ctx do
      office_item = item_fixture()

      header = invoice_payload(%{"subtotal" => 8500.0, "customer_id" => nil})
      line = line_payload(%{"item_id" => 555, "item_uid" => office_item.uid})

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line)
      ])

      [stored] = Repo.all(InvoiceLine)
      assert stored.item_id == office_item.id
    end

    test "parents named the desktop's way, {column}_uid, are found", ctx do
      office_customer = customer_fixture(%{name: "Office Customer"})
      office_item = item_fixture()

      header =
        invoice_payload(%{
          "subtotal" => 8500.0,
          "customer_id" => 404,
          "customer_id_uid" => office_customer.uid
        })

      line = line_payload(%{"item_id" => 405, "item_id_uid" => office_item.uid})

      response =
        push_rows(ctx.till_token, [
          row(10, "invoices", 30, header),
          row(11, "invoice_lines", 90, Map.put(line, "invoice_id_uid", header["uid"]))
        ])

      assert statuses(response) == ["applied", "applied"]
      invoice = Repo.get_by!(Invoice, uid: header["uid"]) |> Repo.preload(:lines)
      assert invoice.customer_id == office_customer.id
      assert [%{item_id: item_id}] = invoice.lines
      assert item_id == office_item.id
    end

    test "a desk cannot attach its invoice to another desk's customer by local id", ctx do
      # POS-02 pushes a customer under its own row 7; POS-01's invoice names
      # customer 7, which on POS-01 is POS-01's own customer.
      push_rows(ctx.other_token, [row(1, "customers", 7, customer_payload(%{"name" => "Other"}))])

      header = invoice_payload(%{"subtotal" => 8500.0})

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      invoice = Repo.get_by!(Invoice, uid: header["uid"]) |> Repo.preload(:customer)
      assert invoice.customer.name == "Sri Balaji Traders"
    end

    test "after the owner merges a desk's customer away, its bills land on the one kept", ctx do
      desk_customer = Repo.one!(from c in Customer, where: c.node_id == ^ctx.till.id)

      kept =
        customer_fixture(%{
          name: "Kept In Office",
          mobile: desk_customer.mobile,
          store_node_id: "CLOUD"
        })

      {:ok, _} = Sales.merge_customers(owner_scope(), kept, desk_customer)

      # The tombstone names the record it was merged into: a desk that holds the two
      # as one record must retire the uid, not delete the customer.
      %{"rows" => rows} = pull(ctx.other_token)

      assert %{"payload" => %{"merged_into" => merged_into}} =
               Enum.find(rows, &(&1["op"] == "delete" and &1["uid"] == desk_customer.uid))

      assert merged_into == kept.uid

      # The till still names its own row 7.
      header = invoice_payload(%{"subtotal" => 8500.0})

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      assert Repo.get_by!(Invoice, uid: header["uid"]).customer_id == kept.id

      # And an edit it sends to the merged-away record does not bring it back.
      [edit] =
        push_rows(ctx.till_token, [
          Map.put(
            row(
              12,
              "customers",
              7,
              %{"uid" => desk_customer.uid, "name" => "Renamed", "mobile" => "1"},
              "update"
            ),
            "updated_at_ms",
            Journal.now_ms()
          )
        ])["results"]

      assert edit["status"] == "kept"
      assert edit["detail"] =~ "merged"
      refute Repo.get_by(Customer, uid: desk_customer.uid)
    end

    test "sync may not delete an invoice", ctx do
      header = invoice_payload(%{"subtotal" => 8500.0})

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      response = push_rows(ctx.till_token, [row(12, "invoices", 30, header, "delete")])
      assert [%{"status" => "refused", "detail" => detail}] = response["results"]
      assert detail =~ "credit note"
      assert Repo.get_by(Invoice, uid: header["uid"])
    end

    test "a credit note is stored against its invoice", ctx do
      header =
        invoice_payload(%{
          "subtotal" => 8500.0,
          "cgst" => 765.0,
          "sgst" => 765.0,
          "grand_total" => 10_030.0
        })

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      note = %{
        "uid" => Ecto.UUID.generate(),
        "credit_note_no" => "CN-2026-0001",
        "original_invoice_id" => 30,
        "date" => "2026-12-09",
        "reason" => "Returned unopened",
        "subtotal" => 8500.0,
        "cgst" => 765.0,
        "sgst" => 765.0,
        "igst" => 0.0,
        "grand_total" => 10_030.0
      }

      note_line = %{
        "uid" => Ecto.UUID.generate(),
        "credit_note_id" => 5,
        "invoice_line_id" => 90,
        "item_id" => 3,
        "qty" => 1.0,
        "rate" => 8500.0,
        "tax_rate" => 18.0,
        "line_total" => 8500.0
      }

      response =
        push_rows(ctx.till_token, [
          row(20, "credit_notes", 5, note),
          row(21, "credit_note_lines", 15, note_line)
        ])

      assert statuses(response) == ["applied", "applied"]
      stored = Repo.get_by!(CreditNote, uid: note["uid"])
      assert stored.original_invoice_id == Repo.get_by!(Invoice, uid: header["uid"]).id
    end

    test "an office cancellation goes to the desk that issued the invoice, only", ctx do
      header = invoice_payload(%{"subtotal" => 8500.0, "payment_type" => "cash"})

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      invoice = Repo.get_by!(Invoice, uid: header["uid"]) |> Repo.preload(:credit_notes)
      invoice = Sales.get_invoice!(invoice.id)

      {:ok, _} = Sales.cancel_invoice(owner_scope(), invoice, "Billed twice")

      rows = pull(ctx.till_token)["rows"]

      assert [%{"table_name" => "invoice_cancellations", "payload" => p}] =
               Enum.filter(rows, &(&1["table_name"] == "invoice_cancellations"))

      assert p["invoice_uid"] == header["uid"]
      assert p["reason"] == "Billed twice"

      refute Enum.any?(
               pull(ctx.other_token)["rows"],
               &(&1["table_name"] == "invoice_cancellations")
             )
    end

    test "desk invoices are not relayed to other desks", ctx do
      header = invoice_payload(%{"subtotal" => 8500.0})

      push_rows(ctx.till_token, [
        row(10, "invoices", 30, header),
        row(11, "invoice_lines", 90, line_payload(%{}))
      ])

      tables =
        pull(ctx.other_token)["rows"]
        |> Enum.map(& &1["table_name"])
        |> Enum.uniq()
        |> Enum.sort()

      assert tables == ["customers", "items"]
    end
  end

  describe "tables kept as sent" do
    test "a price list is kept and relayed to the other desks", ctx do
      price_list = %{"uid" => Ecto.UUID.generate(), "name" => "Wholesale"}

      assert statuses(push_rows(ctx.till_token, [row(1, "price_lists", 2, price_list)])) ==
               ["applied"]

      rows = pull(ctx.other_token)["rows"]
      assert [%{"table_name" => "price_lists", "payload" => %{"name" => "Wholesale"}}] = rows
    end

    test "a payment is no longer kept as sent — it is posted as a receipt", ctx do
      # This used to assert "applied" for a payment that was filed in
      # `sync_raw_rows` and never posted, which is how money taken at a counter
      # could leave the office still showing the full amount owing. Payments are
      # now receipts; see `sync_payment_test.exs`.
      #
      # A payment naming a customer the office has never seen WAITS rather than
      # being quietly kept: the customer may be in a later batch.
      payment = %{"uid" => Ecto.UUID.generate(), "amount" => 500.0, "customer_id" => 7}

      assert statuses(push_rows(ctx.till_token, [row(2, "payments", 9, payment)])) == ["pending"]

      # And a payment is still a ledger row, so sync may not delete one.
      assert statuses(push_rows(ctx.till_token, [row(3, "payments", 9, payment, "delete")])) == [
               "refused"
             ]
    end
  end

  describe "office writes" do
    test "an office customer and item reach every desk; a deletion follows", ctx do
      scope = owner_scope()

      {:ok, customer} =
        Sales.create_customer(scope, %{
          "name" => "Office Customer",
          "mobile" => "9840000000",
          "place_of_supply" => "Tamil Nadu"
        })

      {:ok, item} =
        Catalogue.create_item(scope, %{
          "item_code" => "SVC-AMC",
          "rate" => "1000",
          "tax_rate" => "18",
          "hsn_sac" => "998713"
        })

      assert customer.origin_node == "CLOUD"
      assert customer.updated_at_ms > 0

      %{"rows" => rows, "cursor" => cursor} = pull(ctx.till_token)
      assert Enum.map(rows, & &1["uid"]) == [customer.uid, item.uid]
      assert hd(rows)["payload"]["place_of_supply"] == "TN"
      assert Enum.at(rows, 1)["payload"]["rate"] == 1000.0

      assert pull(ctx.till_token, cursor)["rows"] == []

      {:ok, _} = Catalogue.delete_item(scope, item)
      %{"rows" => [deleted]} = pull(ctx.till_token, cursor)
      assert deleted["op"] == "delete"
      assert deleted["uid"] == item.uid
      assert deleted["origin_node"] == "CLOUD"
    end

    test "an office edit to a desk's customer wins over that desk's older copy", ctx do
      payload = customer_payload()

      push_rows(ctx.till_token, [
        Map.put(row(1, "customers", 7, payload), "updated_at_ms", Journal.now_ms() - 60_000)
      ])

      customer = Repo.get_by!(Customer, uid: payload["uid"])
      {:ok, _} = Sales.update_customer(owner_scope(), customer, %{"mobile" => "9111111111"})

      %{"rows" => [pulled]} = pull(ctx.till_token)
      assert pulled["payload"]["mobile"] == "9111111111"
      assert pulled["origin_node"] == "CLOUD"
    end

    test "the company profile reaches every desk, in the desk's own names", ctx do
      {:ok, _} =
        Company.update_profile(owner_scope(), %{
          "legal_name" => "Kaveri Hardware Pvt Ltd",
          "trade_name" => "Kaveri Hardware",
          "gstin" => "29AACCN5678K1ZS",
          "state" => "Karnataka",
          "address" => "12 MG Road, Bengaluru",
          "invoice_terms" => "Goods once sold are not taken back."
        })

      %{"rows" => [row], "cursor" => cursor} = pull(ctx.till_token)
      assert row["table_name"] == "company_profile"
      assert row["uid"] == Journal.company_uid()
      assert row["origin_node"] == "CLOUD"
      # The desk compares two-letter codes when it splits GST.
      assert row["payload"]["state"] == "KA"
      assert row["payload"]["legal_name"] == "Kaveri Hardware Pvt Ltd"
      assert row["payload"]["trade_name"] == "Kaveri Hardware"
      assert row["payload"]["gstin"] == "29AACCN5678K1ZS"
      assert row["payload"]["pan"] == "AACCN5678K"
      assert row["payload"]["invoice_terms"] == "Goods once sold are not taken back."

      # Every desk, and nothing more until it changes again.
      assert [%{"uid" => _}] = pull(ctx.other_token)["rows"]
      assert pull(ctx.till_token, cursor)["rows"] == []

      # A second save in the same second still arrives as the newer one: the
      # stamp is the journal entry's, not the profile's whole-second updated_at.
      {:ok, _} = Company.update_profile(owner_scope(), %{"trade_name" => "Kaveri Traders"})
      %{"rows" => [again]} = pull(ctx.till_token, cursor)
      assert again["payload"]["trade_name"] == "Kaveri Traders"
      assert again["updated_at_ms"] > row["updated_at_ms"]
    end

    test "a page is limited and the cursor moves through it", ctx do
      scope = owner_scope()

      for n <- 1..5 do
        {:ok, _} = Sales.create_customer(scope, %{"name" => "C#{n}", "mobile" => "98400000#{n}0"})
      end

      conn = api(ctx.till_token) |> post(~p"/api/sync/v2/pull", %{"cursor" => 0, "limit" => 2})
      page = json_response(conn, 200)
      assert length(page["rows"]) == 2
      assert page["more"]

      conn =
        api(ctx.till_token)
        |> post(~p"/api/sync/v2/pull", %{"cursor" => page["cursor"], "limit" => 10})

      page = json_response(conn, 200)
      assert length(page["rows"]) == 3
      refute page["more"]
    end
  end

  test "v2 needs the same credentials as v1", _ctx do
    conn = build_conn() |> put_req_header("content-type", "application/json")
    assert conn |> post(~p"/api/sync/v2", %{"rows" => []}) |> response(401)
    assert build_conn() |> post(~p"/api/sync/v2/pull", %{}) |> response(401)
  end
end
