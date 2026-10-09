defmodule RealinvoiceCloudWeb.Catalogue.ItemLive.Form do
  @moduledoc """
  Adding an item to the office's catalogue, or correcting one.

  Tax is chosen from the GST slabs rather than typed, so a catalogue entry
  cannot carry a rate no invoice should ever charge. The price a customer pays —
  rate plus GST — is worked out as you type by the same `Tax.price_line/1` an
  invoice line uses, so the two can never disagree.

  An item a desk synced up can be corrected here, but that desk owns it: its
  next sync of the item wins, and the form says so first.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_catalogue}}

  alias RealinvoiceCloud.Sales
  alias RealinvoiceCloud.Catalogue
  alias RealinvoiceCloud.Gst.Tax
  alias RealinvoiceCloud.Catalogue.Item

  # The GST slabs in force, as percentages.
  @slabs ~w(0 0.25 3 5 12 18 28)
  @units ~w(Nos Pcs Box Set Pack Kg g Ltr Mtr Sqft Hrs Day Mon Yr)

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(:units, @units)
     |> apply_action(socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :new, _params) do
    socket
    |> assign(:page_title, "New item")
    |> assign(:item, %Item{})
    |> assign_form(Catalogue.change_item(%Item{}, %{"tax_rate" => "18", "uom" => "Nos"}))
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    item = Catalogue.get_item!(id)

    socket
    |> assign(:page_title, item.item_code)
    |> assign(:item, item)
    |> assign_form(Catalogue.change_item(item))
  end

  defp assign_form(socket, changeset) do
    socket
    |> assign(:form, to_form(changeset))
    |> assign(:preview, preview(changeset))
    |> assign(:slabs, slabs_for(Ecto.Changeset.get_field(changeset, :tax_rate)))
  end

  @impl true
  def handle_event("validate", %{"item" => params}, socket) do
    changeset =
      socket.assigns.item
      |> Catalogue.change_item(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"item" => params}, socket) do
    save(socket, socket.assigns.live_action, params)
  end

  defp save(socket, :new, params) do
    case Catalogue.create_item(socket.assigns.current_scope, params) do
      {:ok, item} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{item.item_code} added to the catalogue.")
         |> push_navigate(to: ~p"/items")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  defp save(socket, :edit, params) do
    case Catalogue.update_item(socket.assigns.current_scope, socket.assigns.item, params) do
      {:ok, item} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{item.item_code} updated.")
         |> push_navigate(to: ~p"/items")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  # One unit at this rate, priced like an invoice line. Nothing is shown until
  # there is a rate to price — a preview of ₹0.00 would look like an answer.
  defp preview(changeset) do
    rate = Ecto.Changeset.get_field(changeset, :rate)
    tax_rate = Ecto.Changeset.get_field(changeset, :tax_rate)

    if rate && tax_rate do
      priced = Tax.price_line(%{qty: 1, rate: rate, tax_rate: tax_rate})

      %{
        rate: priced.line_total,
        tax: priced.tax,
        total: Decimal.add(priced.line_total, priced.tax)
      }
    end
  end

  # A desk may have synced a rate that is not a current slab; keep it selectable
  # so editing the item does not silently change its tax.
  defp slabs_for(nil), do: @slabs

  defp slabs_for(%Decimal{} = rate) do
    current = rate |> Decimal.normalize() |> Decimal.to_string(:normal)
    if current in @slabs, do: @slabs, else: @slabs ++ [current]
  end

  defp slabs_for(_rate), do: @slabs

  defp selected_slab(form) do
    case form[:tax_rate].value do
      %Decimal{} = rate -> rate |> Decimal.normalize() |> Decimal.to_string(:normal)
      value -> to_string(value)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:items}
      title={if @live_action == :new, do: "New item", else: @item.item_code}
      subtitle={
        if @live_action == :new,
          do: "Added to the office catalogue, under the #{Sales.cloud_desk()} desk",
          else: "Correcting a catalogue item"
      }
    >
      <:actions>
        <.link navigate={~p"/items"}>
          <.button variant="ghost" size="sm">
            <.icon name="hero-arrow-left" class="mr-1.5 size-4" /> All items
          </.button>
        </.link>
      </:actions>
      
      <div class="grid max-w-5xl gap-10 lg:grid-cols-[minmax(0,1fr)_18rem]">
        <div class="space-y-8">
          <div
            :if={@live_action == :edit and Sales.owned_by_desk?(@item)}
            class="border-y border-border bg-muted/50 px-4 py-3"
          >
            <p class="text-sm font-medium">This item belongs to {@item.store_node_id}</p>
            
            <p class="mt-1 text-xs text-muted-foreground">
              You can correct it here, but that desk owns the record: the next time it
              syncs this item, its version wins. Invoices already raised keep the rate
              they were charged at.
            </p>
          </div>
          
          <.form for={@form} id="item-form" phx-change="validate" phx-submit="save" class="space-y-8">
            <section>
              <.section_heading title="Item" />
              <div class="grid gap-5 sm:grid-cols-2">
                <.form_item>
                  <.form_label field={@form[:item_code]}>Item code</.form_label>
                  
                  <.form_control>
                    <.input
                      field={@form[:item_code]}
                      type="text"
                      placeholder="SW-24P-POE"
                      autocomplete="off"
                      phx-mounted={JS.focus()}
                    />
                  </.form_control>
                  
                  <.form_description>Unique within this desk's catalogue.</.form_description>
                   <.form_message field={@form[:item_code]} />
                </.form_item>
                
                <.form_item>
                  <.form_label field={@form[:uom]}>Unit</.form_label>
                  
                  <.form_control>
                    <.select_input
                      id={@form[:uom].id}
                      name={@form[:uom].name}
                      value={@form[:uom].value}
                    >
                      <option
                        :for={unit <- Enum.uniq(@units ++ List.wrap(@form[:uom].value))}
                        value={unit}
                        selected={@form[:uom].value == unit}
                      >
                        {unit}
                      </option>
                    </.select_input>
                  </.form_control>
                   <.form_message field={@form[:uom]} />
                </.form_item>
                
                <.form_item>
                  <.form_label field={@form[:hsn_sac]}>HSN / SAC code</.form_label>
                  
                  <.form_control>
                    <.input
                      field={@form[:hsn_sac]}
                      type="text"
                      inputmode="numeric"
                      maxlength="8"
                      placeholder="85176290"
                      autocomplete="off"
                      class="tabular-nums"
                    />
                  </.form_control>
                  
                  <.form_description>
                    4, 6 or 8 digits — HSN for goods, SAC (starting 99) for services. Printed on
                    every tax invoice and in GSTR-1 table 12.
                  </.form_description>
                   <.form_message field={@form[:hsn_sac]} />
                </.form_item>
                
                <.form_item class="sm:col-span-2">
                  <.form_label field={@form[:description]}>Description</.form_label>
                  
                  <.form_control>
                    <.input
                      field={@form[:description]}
                      type="text"
                      placeholder="24-port PoE Switch"
                    />
                  </.form_control>
                  
                  <.form_description>What appears on the invoice line.</.form_description>
                   <.form_message field={@form[:description]} />
                </.form_item>
              </div>
            </section>
            
            <section>
              <.section_heading title="Pricing" />
              <div class="grid gap-5 sm:grid-cols-2">
                <.form_item>
                  <.form_label field={@form[:rate]}>Rate (before tax)</.form_label>
                  
                  <.form_control>
                    <.input
                      field={@form[:rate]}
                      type="number"
                      step="0.01"
                      min="0"
                      placeholder="18000.00"
                      class="text-right tabular-nums"
                    />
                  </.form_control>
                   <.form_message field={@form[:rate]} />
                </.form_item>
                
                <.form_item>
                  <.form_label field={@form[:tax_rate]}>GST rate</.form_label>
                  
                  <.form_control>
                    <.select_input
                      id={@form[:tax_rate].id}
                      name={@form[:tax_rate].name}
                      value={selected_slab(@form)}
                    >
                      <option
                        :for={slab <- @slabs}
                        value={slab}
                        selected={selected_slab(@form) == slab}
                      >
                        {slab}%
                      </option>
                    </.select_input>
                  </.form_control>
                   <.form_message field={@form[:tax_rate]} />
                </.form_item>
              </div>
            </section>
            
            <div class="flex gap-2">
              <.button id="save-item" phx-disable-with="Saving…">
                {if @live_action == :new, do: "Add item", else: "Save changes"}
              </.button>
              
              <.link navigate={~p"/items"}>
                <.button type="button" variant="ghost">Cancel</.button>
              </.link>
            </div>
          </.form>
        </div>
        
        <aside id="price-preview" class="h-fit border-y border-border py-5 lg:mt-[1.85rem]">
          <p class="text-2xs font-semibold tracking-wider text-faint-foreground uppercase">
            A customer pays
          </p>
          
          <%= if @preview do %>
            <p class="mt-2 text-xl font-semibold tabular-nums">{money(@preview.total)}</p>
            
            <p class="mt-1 text-xs text-tertiary-foreground tabular-nums">
              per {@form[:uom].value || "unit"}: {money(@preview.rate)} + {money(@preview.tax)} GST
            </p>
            
            <p class="mt-4 text-xs text-muted-foreground">
              Worked out per unit exactly as an invoice line is. Discounts and quantities
              are applied on the invoice.
            </p>
          <% else %>
            <p class="mt-2 text-sm text-tertiary-foreground">
              Enter a rate to see the price with GST.
            </p>
          <% end %>
        </aside>
      </div>
    </Layouts.app>
    """
  end
end
