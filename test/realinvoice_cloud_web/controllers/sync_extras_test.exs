defmodule RealinvoiceCloudWeb.SyncExtrasTest do
  @moduledoc """
  The optional invoice fields (due date, reference, notes, line discount) ride
  the existing sync contract: a desk may send them, and one that does not is
  unaffected (that case is the rest of the ingest suite).
  """
  # Not async: ingest broadcasts on the shared billing topic.
  use RealinvoiceCloudWeb.ConnCase, async: false

  import RealinvoiceCloud.NodesFixtures

  alias RealinvoiceCloud.Billing

  test "a desk can send a due date, reference, notes and a line discount", %{conn: conn} do
    {node, token} = node_with_token(%{name: "POS-09"})

    batch = %{
      "rows" => [
        %{
          "client_id" => "i-1",
          "type" => "item",
          "data" => %{"item_code" => "SW-1", "rate" => "1000.00", "tax_rate" => "18.00"}
        },
        %{
          "client_id" => "v-1",
          "type" => "invoice",
          "data" => %{
            "invoice_no" => "RI-2026-0001",
            "date" => "2026-10-01",
            "due_date" => "2026-10-31",
            "reference_no" => "PO-77",
            "notes" => "Thanks",
            "subtotal" => "900.00",
            "cgst" => "81.00",
            "sgst" => "81.00",
            "igst" => "0.00",
            "grand_total" => "1062.00",
            "payment_type" => "Credit",
            "lines" => [
              %{
                "client_id" => "l-1",
                "item_client_id" => "i-1",
                "qty" => "1",
                "rate" => "1000.00",
                "tax_rate" => "18.00",
                "discount" => "10",
                "line_total" => "900.00"
              }
            ]
          }
        }
      ]
    }

    response =
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> post(~p"/api/sync/ingest", batch)
      |> json_response(200)

    assert response["batch"]["rejected"] == 0

    invoice =
      Billing.get_by_client_id(:invoice, node.id, "v-1") |> then(&Billing.get_invoice!(&1.id))

    assert invoice.due_date == ~D[2026-10-31]
    assert invoice.reference_no == "PO-77"
    assert invoice.notes == "Thanks"
    assert [line] = invoice.lines
    assert Decimal.equal?(line.discount, Decimal.new("10"))
    # The desk's figures are stored as sent, never recomputed.
    assert Decimal.equal?(invoice.grand_total, Decimal.new("1062.00"))
  end
end
