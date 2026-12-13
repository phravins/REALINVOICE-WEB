defmodule RealinvoiceCloudWeb.SyncPaymentTest do
  @moduledoc """
  A payment taken at a till becomes a receipt here.

  Before this it was filed verbatim in `sync_raw_rows` and never posted, so a
  customer who had paid at the counter still showed the full amount owing —
  and the desk was told its batch had been applied. Found by pointing a real
  till at a real back office and then looking in the database rather than at
  the response.
  """
  use RealinvoiceCloudWeb.ConnCase, async: true

  import Ecto.Query
  import RealinvoiceCloud.AccountsFixtures
  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Repo
  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.{Receipt, ReceiptAllocation}

  setup do
    {till, token} = node_with_token(%{name: "POS-PAY"})

    {:ok, customer} =
      Sales.create_customer(owner_scope(), %{
        name: "Paid At The Counter",
        mobile: "9840090909",
        place_of_supply: "Tamil Nadu"
      })

    %{till: till, token: token, customer: Repo.reload!(customer)}
  end

  defp send_rows(token, rows) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> post(~p"/api/sync/v2", %{
      "node_id" => "POS-PAY",
      "sent_at" => "2026-12-11T10:15:00+05:30",
      "rows" => rows
    })
    |> json_response(200)
  end

  defp payment_row(customer, overrides \\ %{}) do
    payload =
      Map.merge(
        %{
          "uid" => Ecto.UUID.generate(),
          "amount" => 500.0,
          "payment_method" => "cash",
          "date" => "2026-12-11",
          "customer_id" => 1,
          "customer_id_uid" => customer.uid,
          "notes" => nil
        },
        Map.get(overrides, "payload", %{})
      )

    %{
      "id" => Map.get(overrides, "id", 1),
      "table_name" => "payments",
      "row_id" => 1,
      "op" => "insert",
      "uid" => payload["uid"],
      "updated_at_ms" => System.system_time(:millisecond),
      "origin_node" => "POS-PAY",
      "payload" => payload
    }
  end

  test "money taken at a till is recorded here", %{token: token, customer: customer} do
    assert %{"results" => [%{"status" => "applied"}]} = send_rows(token, [payment_row(customer)])

    receipt = Repo.one(from r in Receipt, where: r.customer_id == ^customer.id)
    assert Decimal.equal?(receipt.amount, Decimal.new("500.0"))
    assert receipt.mode == "cash"
    # The till, not a person: users are deliberately not synced, so there is
    # nobody here to credit and naming the till is the true answer.
    assert receipt.created_by == "POS-PAY"
    assert receipt.node_id
    # The office's own series. A desk has no receipt numbering of its own.
    assert is_binary(receipt.number) and receipt.number != ""
  end

  test "the same payment sent twice is recorded once", %{token: token, customer: customer} do
    # A desk resends a WHOLE batch on any non-2xx, so this is the ordinary case,
    # not an edge one. Posting the money twice is worse than not posting it: the
    # first looks like an error, the second looks like a customer who overpaid.
    row = payment_row(customer)

    assert %{"results" => [%{"status" => "applied"}]} = send_rows(token, [row])
    assert %{"results" => [%{"status" => "duplicate"}]} = send_rows(token, [%{row | "id" => 2}])

    assert Repo.aggregate(from(r in Receipt, where: r.customer_id == ^customer.id), :count) == 1
  end

  test "a payment against an invoice settles that invoice", %{
    token: token,
    customer: customer
  } do
    invoice = desk_invoice(token, customer)

    row =
      payment_row(customer, %{
        "payload" => %{
          "uid" => Ecto.UUID.generate(),
          "amount" => 500.0,
          "payment_method" => "cash",
          "date" => "2026-12-11",
          "customer_id_uid" => customer.uid,
          "invoice_id_uid" => invoice.uid
        }
      })

    assert %{"results" => [%{"status" => "applied"}]} = send_rows(token, [row])

    allocation = Repo.one(from a in ReceiptAllocation, where: a.invoice_id == ^invoice.id)
    assert allocation, "the receipt has to be allocated, or the bill still reads unpaid"
    assert Decimal.equal?(allocation.amount, Decimal.new("500.0"))
  end

  test "a payment pushed in the same batch as its invoice still settles it", %{
    token: token,
    customer: customer
  } do
    # The ordinary case, and the one that failed live: a till bills and takes
    # the money in one go, so both are in one batch. A document is only stored
    # once all its lines have arrived, at the END of the batch, so the payment
    # cannot see its invoice when its own row is processed — it is held and
    # tried again once the documents are in.
    invoice_uid = Ecto.UUID.generate()
    item_uid = Ecto.UUID.generate()
    line_uid = Ecto.UUID.generate()
    pay_uid = Ecto.UUID.generate()
    now = System.system_time(:millisecond)

    rows = [
      desk_row(80, "items", item_uid, now, %{
        "uid" => item_uid,
        "item_code" => "BOLT-SAME",
        "description" => "Hex bolt",
        "rate" => 250.0,
        "tax_rate" => 18.0,
        "uom" => "NOS"
      }),
      desk_row(81, "invoices", invoice_uid, now, %{
        "uid" => invoice_uid,
        "invoice_no" => "RI-S-2026-0001",
        "date" => "2026-12-11",
        "customer_id_uid" => customer.uid,
        "subtotal" => 1000.0,
        "cgst" => 90.0,
        "sgst" => 90.0,
        "igst" => 0.0,
        "grand_total" => 1180.0,
        "taxable_value" => 1000.0,
        "payment_type" => "credit"
      }),
      desk_row(82, "invoice_lines", line_uid, now, %{
        "uid" => line_uid,
        "invoice_id_uid" => invoice_uid,
        "item_id_uid" => item_uid,
        "qty" => 4.0,
        "rate" => 250.0,
        "tax_rate" => 18.0,
        "line_total" => 1000.0,
        "discount_type" => "none",
        "discount_value" => 0.0,
        "discount_amount" => 0.0,
        "invoice_discount_share" => 0.0,
        "taxable_value" => 1000.0
      }),
      desk_row(83, "payments", pay_uid, now, %{
        "uid" => pay_uid,
        "amount" => 500.0,
        "payment_method" => "cash",
        "date" => "2026-12-11",
        "customer_id_uid" => customer.uid,
        "invoice_id_uid" => invoice_uid
      })
    ]

    response = send_rows(token, rows)
    payment_result = Enum.find(response["results"], &(&1["table_name"] == "payments"))
    assert payment_result["status"] == "applied", "got #{inspect(payment_result)}"

    invoice = Repo.one!(from i in RealinvoiceCloud.Sales.Invoice, where: i.uid == ^invoice_uid)
    allocation = Repo.one(from a in ReceiptAllocation, where: a.invoice_id == ^invoice.id)
    assert allocation, "the bill has to read as part-paid, not fully owing"
    assert Decimal.equal?(allocation.amount, Decimal.new("500.0"))
  end

  defp desk_row(queue_id, table, uid, now, payload) do
    %{
      "id" => queue_id,
      "table_name" => table,
      "row_id" => queue_id,
      "op" => "insert",
      "uid" => uid,
      "updated_at_ms" => now,
      "origin_node" => "POS-PAY",
      "payload" => payload
    }
  end

  test "a payment with no amount is refused rather than recorded as nothing", %{
    token: token,
    customer: customer
  } do
    row =
      payment_row(customer, %{
        "payload" => %{
          "uid" => Ecto.UUID.generate(),
          "amount" => 0,
          "customer_id_uid" => customer.uid
        }
      })

    assert %{"results" => [%{"status" => "refused"}]} = send_rows(token, [row])
    assert Repo.aggregate(Receipt, :count) == 0
  end

  test "a payment for a customer who has not arrived waits instead of vanishing", %{
    token: token
  } do
    row = payment_row(%{uid: Ecto.UUID.generate()})

    assert %{"results" => [%{"status" => status}]} = send_rows(token, [row])
    assert status in ["pending", "refused"], "got #{status}"
    assert Repo.aggregate(Receipt, :count) == 0
  end

  # An invoice pushed by the same till, so a payment has something to settle.
  #
  # Header AND line: a desk document waits in the inbox as `pending` until its
  # lines add up to the header's taxable value, then is stored as one unit.
  defp desk_invoice(token, customer) do
    uid = Ecto.UUID.generate()
    line_uid = Ecto.UUID.generate()
    item_uid = Ecto.UUID.generate()
    now = System.system_time(:millisecond)

    send_rows(token, [
      %{
        "id" => 89,
        "table_name" => "items",
        "row_id" => 89,
        "op" => "insert",
        "uid" => item_uid,
        "updated_at_ms" => now,
        "origin_node" => "POS-PAY",
        "payload" => %{
          "uid" => item_uid,
          "item_code" => "BOLT-PAY",
          "description" => "Hex bolt M8",
          "rate" => 250.0,
          "tax_rate" => 18.0,
          "uom" => "NOS"
        }
      },
      %{
        "id" => 90,
        "table_name" => "invoices",
        "row_id" => 90,
        "op" => "insert",
        "uid" => uid,
        "updated_at_ms" => now,
        "origin_node" => "POS-PAY",
        "payload" => %{
          "uid" => uid,
          "invoice_no" => "RI-P-2026-0001",
          "date" => "2026-12-11",
          "customer_id_uid" => customer.uid,
          "subtotal" => 1000.0,
          "cgst" => 90.0,
          "sgst" => 90.0,
          "igst" => 0.0,
          "grand_total" => 1180.0,
          "taxable_value" => 1000.0,
          "payment_type" => "credit"
        }
      },
      %{
        "id" => 91,
        "table_name" => "invoice_lines",
        "row_id" => 91,
        "op" => "insert",
        "uid" => line_uid,
        "updated_at_ms" => now,
        "origin_node" => "POS-PAY",
        "payload" => %{
          "uid" => line_uid,
          "invoice_id_uid" => uid,
          "item_id_uid" => item_uid,
          "qty" => 4.0,
          "rate" => 250.0,
          "tax_rate" => 18.0,
          "line_total" => 1000.0,
          "discount_type" => "none",
          "discount_value" => 0.0,
          "discount_amount" => 0.0,
          "invoice_discount_share" => 0.0,
          "taxable_value" => 1000.0
        }
      }
    ])

    Repo.one!(from i in RealinvoiceCloud.Sales.Invoice, where: i.uid == ^uid)
  end
end
