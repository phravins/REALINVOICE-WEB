defmodule RealinvoiceCloudWeb.Purchases.VendorLive.Form do
  @moduledoc "Adding or correcting a vendor. A GSTIN fills in the state and PAN."
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_purchases}}

  alias RealinvoiceCloud.Gst.States
  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.Vendor

  @impl true
  def mount(params, _session, socket) do
    vendor = if id = params["id"], do: Purchases.get_vendor!(id), else: %Vendor{}

    {:ok,
     socket
     |> assign(:page_title, if(vendor.id, do: vendor.name, else: "New vendor"))
     |> assign(:vendor, vendor)
     |> assign(:states, Enum.map(States.names(), &{&1, &1}))
     |> assign(:form, to_form(Purchases.change_vendor(vendor)))}
  end

  @impl true
  def handle_event("validate", %{"vendor" => params}, socket) do
    changeset =
      socket.assigns.vendor |> Purchases.change_vendor(params) |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"vendor" => params}, socket) do
    scope = socket.assigns.current_scope

    result =
      if socket.assigns.vendor.id,
        do: Purchases.update_vendor(scope, socket.assigns.vendor, params),
        else: Purchases.create_vendor(scope, params)

    case result do
      {:ok, vendor} ->
        {:noreply,
         socket |> put_flash(:info, "#{vendor.name} saved.") |> push_navigate(to: ~p"/vendors")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:vendors}
      title={@page_title}
      subtitle="A supplier's GST registration decides CGST + SGST or IGST on their bills"
    >
      <.form
        for={@form}
        id="vendor-form"
        phx-change="validate"
        phx-submit="save"
        class="max-w-3xl space-y-8"
      >
        <section class="grid gap-4 sm:grid-cols-2">
          <.field_row field={@form[:name]} label="Name" class="sm:col-span-2" required />
          <.field_row
            field={@form[:gstin]}
            label="GSTIN"
            maxlength="15"
            autocomplete="off"
            hint="Leave blank for an unregistered supplier."
          />
          <.field_row
            field={@form[:state]}
            label="State"
            type="select"
            options={@states}
            prompt="Choose a state"
          />
          <.field_row field={@form[:pan]} label="PAN" maxlength="10" />
          <.field_row
            field={@form[:payment_terms_days]}
            label="Payment terms (days)"
            type="number"
            min="0"
            max="365"
          />
          <.field_row field={@form[:phone]} label="Phone" type="tel" />
          <.field_row field={@form[:email]} label="Email" type="email" />
          <.field_row
            field={@form[:address]}
            label="Address"
            type="textarea"
            rows="3"
            class="sm:col-span-2"
          />
          <.field_row field={@form[:active]} label="Active" type="checkbox" />
        </section>
        <div class="flex gap-2">
          <.button id="save-vendor" phx-disable-with="Saving…">Save vendor</.button>
          <.link navigate={~p"/vendors"}><.button type="button" variant="ghost">Cancel</.button></.link>
        </div>
      </.form>
    </Layouts.app>
    """
  end
end
