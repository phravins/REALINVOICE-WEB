defmodule RealinvoiceCloudWeb.CustomerLive.Form do
  @moduledoc """
  Recording a customer in the back office, or correcting one.

  A customer typed here belongs to the office and is filed under the cloud desk.
  A customer that came up from a till belongs to that till: it can still be
  corrected here, but the desk wins the next time it syncs that record, and the
  form says so rather than letting someone find out later.
  """
  use RealinvoiceCloudWeb, :live_view

  alias RealinvoiceCloud.Billing
  alias RealinvoiceCloud.Billing.Customer

  @impl true
  def mount(params, _session, socket) do
    {:ok, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :new, _params) do
    socket
    |> assign(:page_title, "New customer")
    |> assign(:customer, %Customer{})
    |> assign(:form, to_form(Billing.change_customer()))
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    customer = Billing.get_customer!(id)

    socket
    |> assign(:page_title, customer.name)
    |> assign(:customer, customer)
    |> assign(:form, to_form(Billing.change_customer(customer)))
  end

  @impl true
  def handle_event("validate", %{"customer" => params}, socket) do
    changeset =
      socket.assigns.customer
      |> Billing.change_customer(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"customer" => params}, socket) do
    save(socket, socket.assigns.live_action, params)
  end

  defp save(socket, :new, params) do
    case Billing.create_customer(params) do
      {:ok, customer} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{customer.name} added.")
         |> push_navigate(to: ~p"/customers/#{customer}")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  defp save(socket, :edit, params) do
    case Billing.update_customer(socket.assigns.customer, params) do
      {:ok, customer} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{customer.name} updated.")
         |> push_navigate(to: ~p"/customers/#{customer}")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:customers}
      title={if @live_action == :new, do: "New customer", else: @customer.name}
      subtitle={
        if @live_action == :new,
          do: "Recorded in the back office, filed under the #{Billing.cloud_desk()} desk",
          else: "Correcting a customer record"
      }
    >
      <:actions>
        <.link navigate={back_path(@live_action, @customer)}>
          <.button variant="ghost" size="sm">
            <.icon name="hero-arrow-left" class="mr-1.5 size-4" /> Back
          </.button>
        </.link>
      </:actions>

      <div class="max-w-xl space-y-8">
        <div
          :if={@live_action == :edit and Billing.owned_by_desk?(@customer)}
          class="border-y border-border bg-muted/50 px-4 py-3"
        >
          <p class="text-sm font-medium">This record belongs to {@customer.store_node_id}</p>
          <p class="mt-1 text-xs text-muted-foreground">
            You can correct it here, but that desk owns the record: the next time it
            syncs this customer, its version wins and your change is replaced.
          </p>
        </div>

        <.form
          for={@form}
          id="customer-form"
          phx-change="validate"
          phx-submit="save"
          class="space-y-5"
        >
          <.form_item>
            <.form_label field={@form[:name]}>Name</.form_label>
            <.form_control>
              <.input
                field={@form[:name]}
                type="text"
                placeholder="Vaanavil Systems Pvt Ltd"
                phx-mounted={JS.focus()}
              />
            </.form_control>
            <.form_message field={@form[:name]} />
          </.form_item>

          <.form_item>
            <.form_label field={@form[:gstin]}>GSTIN</.form_label>
            <.form_control>
              <.input
                field={@form[:gstin]}
                type="text"
                placeholder="33AABCV1234M1Z7"
                autocomplete="off"
              />
            </.form_control>
            <.form_description>
              Leave blank for an unregistered customer.
            </.form_description>
            <.form_message field={@form[:gstin]} />
          </.form_item>

          <.form_item>
            <.form_label field={@form[:place_of_supply]}>Place of supply</.form_label>
            <.form_control>
              <.input field={@form[:place_of_supply]} type="text" placeholder="Tamil Nadu" />
            </.form_control>
            <.form_description>
              Decides whether an invoice to this customer is CGST + SGST or IGST.
            </.form_description>
            <.form_message field={@form[:place_of_supply]} />
          </.form_item>

          <.form_item>
            <.form_label field={@form[:mobile]}>Mobile</.form_label>
            <.form_control>
              <.input field={@form[:mobile]} type="text" placeholder="+91 98400 11223" />
            </.form_control>
            <.form_message field={@form[:mobile]} />
          </.form_item>

          <div class="flex gap-2 pt-2">
            <.button id="save-customer" phx-disable-with="Saving…">
              {if @live_action == :new, do: "Add customer", else: "Save changes"}
            </.button>
            <.link navigate={back_path(@live_action, @customer)}>
              <.button type="button" variant="ghost">Cancel</.button>
            </.link>
          </div>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  defp back_path(:new, _customer), do: ~p"/customers"
  defp back_path(:edit, customer), do: ~p"/customers/#{customer}"
end
