defmodule RealinvoiceCloudWeb.Settings.UsersLive do
  @moduledoc """
  Back-office accounts and their roles. Owner only.

  There is no self-service sign-up: the owner adds each person with a role and
  a first password, which they change from their own settings. Changing a role
  or deactivating an account ends that person's sessions immediately.
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_users}}

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Accounts.Permissions
  alias RealinvoiceCloud.Accounts.User
  alias RealinvoiceCloudWeb.SettingsShell
  alias RealinvoiceCloudWeb.UserAuth

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Users & roles")
     |> assign(:roles, Enum.map(User.roles(), &{Permissions.label(&1), &1}))
     |> assign(:form, to_form(Accounts.change_new_user(), as: :user))
     |> load()}
  end

  defp load(socket), do: assign(socket, :users, Accounts.list_users())

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    form =
      params |> Accounts.change_new_user() |> Map.put(:action, :validate) |> to_form(as: :user)

    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("create", %{"user" => params}, socket) do
    case Accounts.create_user(socket.assigns.current_scope, params) do
      {:ok, user} ->
        {:noreply,
         socket
         |> load()
         |> assign(:form, to_form(Accounts.change_new_user(), as: :user))
         |> put_flash(:info, "#{user.email} added as #{Permissions.label(user.role)}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :user))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event("role", %{"user_id" => id, "role" => role}, socket) do
    user = Accounts.get_user!(id)

    case Accounts.update_user_role(socket.assigns.current_scope, user, role) do
      {:ok, {saved, tokens}} ->
        UserAuth.disconnect_sessions(tokens)

        {:noreply,
         socket
         |> load()
         |> put_flash(:info, "#{saved.email} is now #{Permissions.label(saved.role)}.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, put_flash(socket, :error, "That is not a role.")}

      {:error, reason} ->
        {:noreply, socket |> load() |> put_flash(:error, refusal(reason))}
    end
  end

  def handle_event("active", %{"id" => id, "active" => active}, socket) do
    user = Accounts.get_user!(id)

    case Accounts.set_user_active(socket.assigns.current_scope, user, active == "true") do
      {:ok, {saved, tokens}} ->
        UserAuth.disconnect_sessions(tokens)
        verb = if saved.active, do: "reactivated", else: "deactivated and signed out"
        {:noreply, socket |> load() |> put_flash(:info, "#{saved.email} #{verb}.")}

      {:error, reason} when is_atom(reason) ->
        {:noreply, put_flash(socket, :error, refusal(reason))}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "That could not be done.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <SettingsShell.shell flash={@flash} current_scope={@current_scope} tab={:users}>
      <section class="mb-10">
        <.section_heading
          title="People"
          description="Who can sign in to the back office, and what each may do."
        />
        <div class="overflow-x-auto rounded-lg border border-border">
          <.table id="users">
            <.table_header>
              <.table_row>
                <.sno_head />
                <.table_head>Person</.table_head>

                <.table_head>Role</.table_head>

                <.table_head>Status</.table_head>

                <.table_head><span class="sr-only">Actions</span></.table_head>
              </.table_row>
            </.table_header>

            <.table_body>
              <.table_row :for={user <- @users} id={"user-#{user.id}"}>
                <.sno_cell />
                <.table_cell>
                  <span class="font-medium">{user.name || user.email}</span>
                  <span :if={user.name} class="block text-xs text-tertiary-foreground">{user.email}</span>
                </.table_cell>

                <.table_cell>
                  <%= if user.id == @current_scope.user.id do %>
                    {Permissions.label(user.role)}
                    <span class="text-xs text-tertiary-foreground">(you)</span>
                  <% else %>
                    <form phx-change="role" id={"role-form-#{user.id}"}>
                      <input type="hidden" name="user_id" value={user.id} />
                      <.select_input
                        id={"role-#{user.id}"}
                        name="role"
                        value={user.role}
                        class="h-8 w-40"
                      >
                        <option
                          :for={{label, value} <- @roles}
                          value={value}
                          selected={user.role == value}
                        >
                          {label}
                        </option>
                      </.select_input>
                    </form>
                  <% end %>
                </.table_cell>

                <.table_cell>
                  <span :if={user.active} class="text-muted-foreground">Active</span>
                  <span :if={!user.active} class="text-destructive">Deactivated</span>
                </.table_cell>

                <.table_cell class="text-right">
                  <.button
                    :if={user.id != @current_scope.user.id}
                    size="sm"
                    variant="ghost"
                    phx-click="active"
                    phx-value-id={user.id}
                    phx-value-active={to_string(!user.active)}
                    data-confirm={
                      if user.active, do: "Deactivate #{user.email}? They are signed out at once."
                    }
                    data-confirm-tone="danger"
                    data-confirm-ok="Deactivate"
                  >
                    {if user.active, do: "Deactivate", else: "Reactivate"}
                  </.button>
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>
      </section>

      <section>
        <.section_heading
          title="Add a person"
          description="They sign in with this email and password, then change the password under Account & security."
        />
        <.form
          for={@form}
          id="new-user-form"
          phx-change="validate"
          phx-submit="create"
          class="grid gap-4 sm:grid-cols-2"
        >
          <.field_row field={@form[:name]} label="Name" />
          <.field_row field={@form[:email]} label="Email" type="email" autocomplete="off" />
          <.field_row
            field={@form[:password]}
            label="First password"
            type="password"
            autocomplete="new-password"
            hint="At least 12 characters."
          /> <.field_row field={@form[:role]} label="Role" type="select" options={@roles} />
          <div class="sm:col-span-2">
            <ul class="mb-4 space-y-1 text-xs text-muted-foreground">
              <li :for={{label, role} <- @roles}>
                <span class="font-medium text-foreground">{label}</span>
                — {Permissions.description(role)}
              </li>
            </ul>
            <.button id="create-user" phx-disable-with="Adding…">Add person</.button>
          </div>
        </.form>
      </section>
    </SettingsShell.shell>
    """
  end
end
