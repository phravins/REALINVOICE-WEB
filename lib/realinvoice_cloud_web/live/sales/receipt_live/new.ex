defmodule RealinvoiceCloudWeb.Sales.ReceiptLive.New do
  @moduledoc "Recording money received from a customer and the invoices it settles."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_receipts}}

  import RealinvoiceCloudWeb.SettlementForm

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Receipt
  alias RealinvoiceCloud.Sales.Receipts

  @fields ~w(customer_id date mode amount tds_amount reference notes)

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Record receipt")
     |> assign(:customers, Sales.list_customers())
     |> assign(:errors, [])
     |> assign(:allocations, %{})
     |> assign(:form, %{
       "customer_id" => params["customer_id"] || "",
       "date" => Date.to_iso8601(Date.utc_today()),
       "mode" => "UPI",
       "amount" => "",
       "tds_amount" => "0",
       "reference" => "",
       "notes" => ""
     })
     |> load_open()}
  end

  defp load_open(socket) do
    open =
      case socket.assigns.form["customer_id"] do
        "" -> []
        id -> id |> String.to_integer() |> Receipts.open_invoices_for_customer()
      end

    assign(socket, :open_items, open)
  end

  @impl true
  def handle_event("change", params, socket) do
    changed? = params["customer_id"] != socket.assigns.form["customer_id"]
    socket = assign(socket, :form, Map.merge(socket.assigns.form, Map.take(params, @fields)))

    socket =
      if changed?,
        do: socket |> assign(:allocations, %{}) |> load_open(),
        else: assign(socket, :allocations, params["allocations"] || socket.assigns.allocations)

    {:noreply, socket}
  end

  def handle_event("auto", _params, socket) do
    available =
      Decimal.add(
        parse_decimal(socket.assigns.form["amount"]),
        parse_decimal(socket.assigns.form["tds_amount"])
      )

    {:noreply, assign(socket, :allocations, auto_allocate(socket.assigns.open_items, available))}
  end

  def handle_event("save", params, socket) do
    form = Map.merge(socket.assigns.form, Map.take(params, @fields))
    allocations = params["allocations"] || socket.assigns.allocations

    attrs =
      Map.put(
        form,
        "allocations",
        Enum.map(allocations, fn {id, amount} -> %{"invoice_id" => id, "amount" => amount} end)
      )

    case Receipts.create_receipt(socket.assigns.current_scope, attrs) do
      {:ok, receipt} ->
        {:noreply,
         socket
         |> put_flash(:info, "Receipt #{receipt.number} recorded.")
         |> push_navigate(to: ~p"/receipts")}

      {:error, %Ecto.Changeset{} = changeset} ->
        errors =
          Ecto.Changeset.traverse_errors(changeset, &translate_error/1)
          |> Enum.flat_map(fn
            {field, msgs} when is_list(msgs) ->
              Enum.map(msgs, &"#{Phoenix.Naming.humanize(field)} #{&1}")

            _ ->
              []
          end)

        {:noreply, socket |> assign(:form, form) |> assign(:errors, errors)}

      {:error, reason} ->
        {:noreply, socket |> assign(:form, form) |> assign(:errors, [refusal(reason)])}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:receipts}
      title="Record receipt"
      subtitle="Money in — received from a customer, set against their open sales invoices"
    >
      <.settlement_form
        id="receipt-form"
        party_label="Customer"
        party_field="customer_id"
        parties={@customers}
        form={@form}
        modes={Receipt.modes()}
        open_items={@open_items}
        allocations={@allocations}
        doc_label="invoices"
        doc_number={& &1.invoice_no}
        doc_date={& &1.date}
        errors={@errors}
        cancel_path={~p"/receipts"}
        submit_label="Record receipt"
      />
    </Layouts.app>
    """
  end
end
