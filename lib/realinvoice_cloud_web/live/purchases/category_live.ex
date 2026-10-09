defmodule RealinvoiceCloudWeb.Purchases.CategoryLive do
  @moduledoc """
  Purchase and expense categories: what each purchase line was for, its usual
  GST rate, and whether its input tax can be claimed.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :view_purchases}}

  alias RealinvoiceCloud.Purchases
  alias RealinvoiceCloud.Purchases.ExpenseCategory

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Expense categories")
     |> assign(:editing, nil)
     |> assign(:form, to_form(Purchases.change_category(%ExpenseCategory{})))
     |> load()}
  end

  defp load(socket), do: assign(socket, :categories, Purchases.list_categories())

  @impl true
  def handle_event("edit", %{"id" => id}, socket) do
    category = Purchases.get_category!(id)

    {:noreply,
     socket
     |> assign(:editing, category)
     |> assign(:form, to_form(Purchases.change_category(category)))}
  end

  def handle_event("new", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign(:form, to_form(Purchases.change_category(%ExpenseCategory{})))}
  end

  def handle_event("validate", %{"expense_category" => params}, socket) do
    changeset =
      (socket.assigns.editing || %ExpenseCategory{})
      |> Purchases.change_category(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("save", %{"expense_category" => params}, socket) do
    scope = socket.assigns.current_scope

    result =
      if socket.assigns.editing,
        do: Purchases.update_category(scope, socket.assigns.editing, params),
        else: Purchases.create_category(scope, params)

    case result do
      {:ok, category} ->
        {:noreply,
         socket
         |> load()
         |> assign(:editing, nil)
         |> assign(:form, to_form(Purchases.change_category(%ExpenseCategory{})))
         |> put_flash(:info, "#{category.name} saved.")}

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
      active={:categories}
      title="Expense categories"
      subtitle="Group purchases for reports; mark blocked credits (Section 17(5)) as not claimable"
    >
      <div class="grid gap-8 lg:grid-cols-[minmax(0,1fr)_22rem]">
        <.record_table id="categories" rows={@categories} row_id={&"category-#{&1.id}"}>
          <:col :let={c} label="Category">
            <span class="font-medium">{c.name}</span>
            <span :if={!c.active} class="ml-1.5 text-xs text-tertiary-foreground">inactive</span>
          </:col>
          
          <:col :let={c} label="Kind">{String.capitalize(c.kind)}</:col>
          
          <:col :let={c} label="Usual GST" align="right">{percent(c.default_tax_rate)}</:col>
          
          <:col :let={c} label="Input credit">
            {if c.itc_eligible, do: "Claimable", else: "Blocked"}
          </:col>
          
          <:action :let={c}>
            <.button
              :if={can?(@current_scope, :manage_purchases)}
              size="sm"
              variant="ghost"
              phx-click="edit"
              phx-value-id={c.id}
            >
              Edit
            </.button>
          </:action>
        </.record_table>
        
        <section
          :if={can?(@current_scope, :manage_purchases)}
          class="h-fit rounded-lg border border-border p-4"
        >
          <.section_heading title={if @editing, do: "Edit #{@editing.name}", else: "Add a category"} />
          <.form
            for={@form}
            id="category-form"
            phx-change="validate"
            phx-submit="save"
            class="space-y-4"
          >
            <.field_row field={@form[:name]} label="Name" required />
            <.field_row
              field={@form[:kind]}
              label="Kind"
              type="select"
              options={[{"Purchase (stock)", "purchase"}, {"Expense", "expense"}]}
            />
            <.field_row
              field={@form[:default_tax_rate]}
              label="Usual GST rate (%)"
              type="number"
              step="0.01"
              min="0"
              max="100"
            />
            <.field_row
              field={@form[:itc_eligible]}
              label="Input tax credit can be claimed"
              type="checkbox"
            /> <.field_row field={@form[:active]} label="Active" type="checkbox" />
            <div class="flex gap-2">
              <.button id="save-category" size="sm">Save</.button>
              <.button :if={@editing} type="button" size="sm" variant="ghost" phx-click="new">Cancel</.button>
            </div>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
