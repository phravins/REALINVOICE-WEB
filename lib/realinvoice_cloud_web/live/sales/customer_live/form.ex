defmodule RealinvoiceCloudWeb.Sales.CustomerLive.Form do
  @moduledoc """
  Recording a customer in the back office, or correcting one.

  Place of supply is picked from India's states rather than typed: the
  CGST + SGST vs IGST decision compares it with the home state, and a typo there
  would silently charge the wrong tax. Typing a GSTIN fills it in from the
  GSTIN's state code, and says so if the two later disagree — they can
  legitimately differ (goods shipped elsewhere), so it is a hint, not an error.

  A customer typed here belongs to the office and is filed under the cloud desk.
  A customer that came up from a till belongs to that till: it can still be
  corrected here, but the desk wins the next time it syncs that record.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_sales}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Sales.Customer
  alias RealinvoiceCloud.Gst.Tax
  alias RealinvoiceCloud.Gst.States

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(:states, States.names())
     |> assign(:home_state, Tax.home_state())
     |> apply_action(socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :new, _params) do
    socket
    |> assign(:page_title, "New customer")
    |> assign(:customer, %Customer{})
    # Nothing has been filled from a GSTIN yet.
    |> assign(:autofilled, nil)
    |> assign_form(Sales.change_customer())
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    customer = Sales.get_customer!(id)

    socket
    |> assign(:page_title, customer.name)
    |> assign(:customer, customer)
    |> assign(:autofilled, nil)
    |> assign_form(Sales.change_customer(customer))
  end

  defp assign_form(socket, changeset) do
    gstin = Ecto.Changeset.get_field(changeset, :gstin)
    place = Ecto.Changeset.get_field(changeset, :place_of_supply)
    gstin_state = States.from_gstin(gstin)

    socket
    |> assign(:form, to_form(changeset))
    |> assign(:gstin_state, gstin_state)
    |> assign(:pan, States.pan_from_gstin(gstin))
    |> assign(:place, place)
    |> assign(:mismatch?, gstin_state != nil and place not in [nil, ""] and place != gstin_state)
  end

  @impl true
  def handle_event("validate", %{"customer" => params}, socket) do
    {params, autofilled} = autofill_state(params, socket.assigns.autofilled)

    changeset =
      socket.assigns.customer
      |> Sales.change_customer(params)
      |> Map.put(:action, :validate)

    {:noreply, socket |> assign(:autofilled, autofilled) |> assign_form(changeset)}
  end

  def handle_event("save", %{"customer" => params}, socket) do
    save(socket, socket.assigns.live_action, params)
  end

  # Fill place of supply from the GSTIN when the user has not chosen one, or
  # when what is there is still our own earlier guess. Never overwrite a state
  # the user picked themselves.
  defp autofill_state(params, autofilled) do
    gstin_state = States.from_gstin(params["gstin"])
    place = params["place_of_supply"]

    if gstin_state && (place in [nil, ""] or place == autofilled) do
      {Map.put(params, "place_of_supply", gstin_state), gstin_state}
    else
      {params, autofilled}
    end
  end

  defp save(socket, :new, params) do
    case Sales.create_customer(socket.assigns.current_scope, params) do
      {:ok, customer} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{customer.name} added.")
         |> push_navigate(to: ~p"/customers/#{customer}")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp save(socket, :edit, params) do
    case Sales.update_customer(socket.assigns.current_scope, socket.assigns.customer, params) do
      {:ok, customer} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{customer.name} updated.")
         |> push_navigate(to: ~p"/customers/#{customer}")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  # A desk may have synced a place of supply that is not one of the canonical
  # names; keep it selectable so opening the record does not change it.
  defp state_options(states, place) do
    if place in [nil, ""] or place in states, do: states, else: [place | states]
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
          do: "Recorded in the back office, filed under the #{Sales.cloud_desk()} desk",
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
      
      <div class="grid max-w-5xl gap-10 lg:grid-cols-[minmax(0,1fr)_18rem]">
        <div class="space-y-8">
          <div
            :if={@live_action == :edit and Sales.owned_by_desk?(@customer)}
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
            class="space-y-8"
          >
            <section>
              <.section_heading title="Business" />
              <div class="grid gap-5 sm:grid-cols-2">
                <.form_item class="sm:col-span-2">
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
                  <.form_label field={@form[:mobile]}>Mobile</.form_label>
                  
                  <.form_control>
                    <.input field={@form[:mobile]} type="tel" placeholder="+91 98400 11223" />
                  </.form_control>
                   <.form_message field={@form[:mobile]} />
                </.form_item>
                
                <.form_item class="sm:col-span-2">
                  <.form_label field={@form[:address]}>Billing address</.form_label>
                  
                  <.form_control>
                    <.textarea
                      field={@form[:address]}
                      rows="3"
                    />
                  </.form_control>
                  
                  <.form_description>
                    Printed under "Bill to" — a tax invoice must carry the recipient's address.
                  </.form_description>
                   <.form_message field={@form[:address]} />
                </.form_item>
              </div>
            </section>
            
            <section>
              <.section_heading
                title="Tax registration"
                description="Leave the GSTIN blank for an unregistered customer."
              />
              <div class="grid gap-5 sm:grid-cols-2">
                <.form_item>
                  <.form_label field={@form[:gstin]}>GSTIN</.form_label>
                  
                  <.form_control>
                    <.input
                      field={@form[:gstin]}
                      type="text"
                      placeholder="33AABCV1234M1ZG"
                      autocomplete="off"
                      phx-debounce="250"
                      class="uppercase"
                    />
                  </.form_control>
                  
                  <.form_description :if={@pan}>
                    PAN {@pan}<span :if={@gstin_state}> · registered in {@gstin_state}</span>
                  </.form_description>
                   <.form_message field={@form[:gstin]} />
                </.form_item>
                
                <.form_item>
                  <.form_label field={@form[:place_of_supply]}>Place of supply</.form_label>
                  
                  <.form_control>
                    <.select_input
                      id={@form[:place_of_supply].id}
                      name={@form[:place_of_supply].name}
                      value={@place}
                      prompt="Choose a state"
                    >
                      <option
                        :for={state <- state_options(@states, @place)}
                        value={state}
                        selected={@place == state}
                      >
                        {state}
                      </option>
                    </.select_input>
                  </.form_control>
                  
                  <.form_description :if={@mismatch?}>
                    The GSTIN is registered in {@gstin_state}. That is fine if the goods
                    or services are supplied in {@place}.
                  </.form_description>
                   <.form_message field={@form[:place_of_supply]} />
                </.form_item>
              </div>
            </section>
            
            <div class="flex gap-2">
              <.button id="save-customer" phx-disable-with="Saving…">
                {if @live_action == :new, do: "Add customer", else: "Save changes"}
              </.button>
              
              <.link navigate={back_path(@live_action, @customer)}>
                <.button type="button" variant="ghost">Cancel</.button>
              </.link>
            </div>
          </.form>
        </div>
        
        <aside id="tax-treatment" class="h-fit border-y border-border py-5 lg:mt-[1.85rem]">
          <p class="text-2xs font-semibold tracking-wider text-faint-foreground uppercase">
            How they are taxed
          </p>
          
          <%= cond do %>
            <% @place in [nil, ""] -> %>
              <p class="mt-2 text-sm text-tertiary-foreground">
                Choose a place of supply, or type a GSTIN, to see which GST applies.
              </p>
            <% Tax.intra_state?(@place) -> %>
              <p class="mt-2 text-base font-semibold">CGST + SGST</p>
              
              <p class="mt-1 text-xs text-muted-foreground">
                {@place} is your home state, so the tax is split evenly between the
                centre and the state.
              </p>
            <% true -> %>
              <p class="mt-2 text-base font-semibold">IGST</p>
              
              <p class="mt-1 text-xs text-muted-foreground">
                {@place} is outside {@home_state}, so the whole tax is charged as IGST.
              </p>
          <% end %>
        </aside>
      </div>
    </Layouts.app>
    """
  end

  defp back_path(:new, _customer), do: ~p"/customers"
  defp back_path(:edit, customer), do: ~p"/customers/#{customer}"
end
