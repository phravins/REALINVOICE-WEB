defmodule RealinvoiceCloudWeb.Purchases.PaymentLive.New do
  @moduledoc "Recording a payment to a vendor and the bills it settles."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_purchases}}

  import RealinvoiceCloudWeb.SettlementForm

  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.VendorPayment

  @fields ~w(vendor_id date mode amount tds_amount reference notes)

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Record vendor payment")
     |> assign(:vendors, Purchases.list_vendors())
     |> assign(:errors, [])
     |> assign(:allocations, %{})
     |> assign(:form, %{
       "vendor_id" => params["vendor_id"] || "",
       "date" => Date.to_iso8601(Date.utc_today()),
       "mode" => "Bank",
       "amount" => "",
       "tds_amount" => "0",
       "reference" => "",
       "notes" => ""
     })
     |> load_open()}
  end

  defp load_open(socket) do
    open =
      case socket.assigns.form["vendor_id"] do
        "" ->
          []

        id ->
          id
          |> String.to_integer()
          |> Purchases.open_bills_for_vendor()
          |> Enum.map(&{&1, Purchases.bill_outstanding(&1)})
      end

    assign(socket, :open_items, open)
  end

  @impl true
  def handle_event("change", params, socket) do
    vendor_changed? = params["vendor_id"] != socket.assigns.form["vendor_id"]
    socket = assign(socket, :form, Map.merge(socket.assigns.form, Map.take(params, @fields)))

    socket =
      if vendor_changed?,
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
        Enum.map(allocations, fn {id, amount} ->
          %{"purchase_bill_id" => id, "amount" => amount}
        end)
      )

    case Purchases.create_payment(socket.assigns.current_scope, attrs) do
      {:ok, payment} ->
        {:noreply,
         socket
         |> put_flash(:info, "Payment #{payment.number} recorded.")
         |> push_navigate(to: ~p"/payments")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> assign(:form, form) |> assign(:errors, changeset_errors(changeset))}

      {:error, reason} ->
        {:noreply, socket |> assign(:form, form) |> assign(:errors, [refusal(reason)])}
    end
  end

  defp changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, &translate_error/1)
    |> Enum.flat_map(fn
      {field, msgs} when is_list(msgs) ->
        Enum.map(msgs, &"#{Phoenix.Naming.humanize(field)} #{&1}")

      _ ->
        []
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:payments}
      title="Record vendor payment"
      subtitle="Money out — paid to a vendor, set against their open purchase bills"
    >
      <.settlement_form
        id="payment-form"
        party_label="Vendor"
        party_field="vendor_id"
        parties={@vendors}
        form={@form}
        modes={VendorPayment.modes()}
        open_items={@open_items}
        allocations={@allocations}
        doc_label="bills"
        doc_number={&"#{&1.reference} · #{&1.bill_no}"}
        doc_date={& &1.bill_date}
        errors={@errors}
        cancel_path={~p"/payments"}
        submit_label="Record payment"
      />
    </Layouts.app>
    """
  end
end
