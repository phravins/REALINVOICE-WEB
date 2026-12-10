defmodule RealinvoiceCloudWeb.Connectivity.NodeLive.Index do
  @moduledoc """
  Registering, rotating and revoking the billing desks allowed to sync.

  Owner only. A desk's credentials (API token and signing secret) are shown
  once, on this page, and never again: the server keeps only the token's
  SHA-256 and the secret encrypted, so there is deliberately no "show again".
  """
  use RealinvoiceCloudWeb, :live_view

  on_mount {RealinvoiceCloudWeb.UserAuth, {:require, :manage_nodes}}

  alias RealinvoiceCloud.Connectivity.Nodes

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Billing desks")
     |> assign(:form, to_form(Nodes.change_node_registration()))
     |> assign(:registering?, false)
     # Held in memory for this one render only; never written down anywhere.
     |> assign(:issued, nil)
     |> assign(:issued_node, nil)
     |> load_nodes()}
  end

  defp load_nodes(socket) do
    nodes = Nodes.list_nodes()

    socket
    |> assign(:nodes, nodes)
    |> assign(:active_count, Enum.count(nodes, &(&1.status == "active")))
  end

  @impl true
  def handle_event("start_registration", _params, socket) do
    {:noreply,
     socket
     |> assign(:registering?, true)
     |> assign(:issued, nil)
     |> assign(:issued_node, nil)
     |> assign(:form, to_form(Nodes.change_node_registration()))}
  end

  def handle_event("cancel_registration", _params, socket) do
    {:noreply, assign(socket, registering?: false)}
  end

  def handle_event("validate", %{"node" => params}, socket) do
    changeset =
      Nodes.change_node_registration(%RealinvoiceCloud.Connectivity.Node{}, params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  def handle_event("register", %{"node" => params}, socket) do
    case Nodes.register_node(socket.assigns.current_scope, params) do
      {:ok, node, credentials} ->
        {:noreply,
         socket
         |> assign(:registering?, false)
         |> assign(:issued_node, node)
         |> assign(:issued, credentials)
         |> load_nodes()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event("dismiss_token", _params, socket) do
    {:noreply, assign(socket, issued: nil, issued_node: nil)}
  end

  def handle_event("rotate", %{"id" => id}, socket) do
    case Nodes.rotate_credentials(socket.assigns.current_scope, Nodes.get_node!(id)) do
      {:ok, node, credentials} ->
        {:noreply,
         socket
         |> assign(:issued_node, node)
         |> assign(:issued, credentials)
         |> load_nodes()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event(event, %{"id" => id}, socket) when event in ["revoke", "reinstate"] do
    node = Nodes.get_node!(id)
    scope = socket.assigns.current_scope

    result =
      if event == "revoke",
        do: Nodes.revoke_node(scope, node),
        else: Nodes.reinstate_node(scope, node)

    message =
      if event == "revoke",
        do: "#{node.name} can no longer sync. Its credentials stop working immediately.",
        else: "#{node.name} can sync again with its existing credentials."

    case result do
      {:ok, _node} -> {:noreply, socket |> put_flash(:info, message) |> load_nodes()}
      {:error, reason} -> {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event(event, %{"id" => id}, socket) when event in ["pause", "resume"] do
    node = Nodes.get_node!(id)
    scope = socket.assigns.current_scope

    result =
      if event == "pause",
        do: Nodes.pause_node(scope, node),
        else: Nodes.resume_node(scope, node)

    # Said in terms of what the desk does, not what the row says: "stops sending" is
    # the thing somebody is deciding about, and it is deliberately NOT the language
    # used for revoking, which takes the credentials away.
    message =
      if event == "pause",
        do:
          "#{node.name} will stop sending until you turn it back on. " <>
            "Its credentials are untouched, and it keeps billing on its own.",
        else: "#{node.name} will sync again."

    case result do
      {:ok, _node} -> {:noreply, socket |> put_flash(:info, message) |> load_nodes()}
      {:error, reason} -> {:noreply, put_flash(socket, :error, refusal(reason))}
    end
  end

  def handle_event("signing_mode", %{"id" => id, "mode" => mode}, socket) do
    node = Nodes.get_node!(id)

    case Nodes.set_signing_mode(socket.assigns.current_scope, node, mode) do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{saved.name} now sends #{saved.signing_mode} requests.")
         |> load_nodes()}

      {:error, :no_secret} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Rotate #{node.name}'s credentials first to give it a signing secret."
         )}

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
      active={:nodes}
      title="Billing desks"
      subtitle="The billing desks allowed to sync into this account"
    >
      <:actions>
        <.button :if={!@registering?} size="sm" phx-click="start_registration">
          <.icon name="hero-plus" class="mr-1.5 size-4" /> Register new node
        </.button>
      </:actions>

      <div class="max-w-6xl space-y-10">
        <.issued_token_panel :if={@issued} node={@issued_node} credentials={@issued} />
        <.registration_form :if={@registering?} form={@form} />
        <section>
          <.section_heading
            title="Registered desks"
            description="A desk can only sync while it is active. Revoking takes effect on its very next request."
          />
          <div :if={@nodes != []} class="overflow-x-auto">
            <.table>
              <.table_header>
                <.table_row>
                  <.sno_head />
                  <.table_head icon="hero-user">Name</.table_head>

                  <.table_head icon="hero-check-circle">Status</.table_head>

                  <.table_head icon="hero-clock">Last seen</.table_head>

                  <.table_head>Registered</.table_head>

                  <.table_head class="text-right">Actions</.table_head>
                </.table_row>
              </.table_header>

              <.table_body>
                <.table_row :for={node <- @nodes}>
                  <.sno_cell />
                  <.table_cell class="align-middle font-medium">
                    <div class="flex items-center gap-2 whitespace-nowrap">
                      <span>{node.name}</span>
                      <span
                        :if={node.signing_mode == "legacy"}
                        class="inline-flex shrink-0 items-center rounded bg-chart-4/15 px-1.5 py-0.5 text-2xs font-medium leading-none whitespace-nowrap"
                        title="Unsigned requests are still accepted from this desk. Update its app, then switch it to signed."
                      >
                        legacy · unsigned
                      </span>
                    </div>
                  </.table_cell>

                  <.table_cell class="align-middle">
                    <div class="flex flex-wrap items-center gap-1.5">
                      <.badge variant={if node.status == "active", do: "secondary", else: "outline"}>
                        {node.status}
                      </.badge>
                      <%!-- Beside the status rather than replacing it: a paused desk is
                            still active, and conflating the two would make "paused" look
                            like its credentials had been taken away. --%>
                      <.badge
                        :if={node.sync_paused}
                        variant="outline"
                        title={
                          "Paused#{if node.sync_paused_at, do: " " <> datetime(node.sync_paused_at), else: ""}. Its credentials are untouched and it keeps billing on its own."
                        }
                      >
                        paused
                      </.badge>
                    </div>
                  </.table_cell>

                  <.table_cell class="whitespace-nowrap align-middle">
                    <span :if={node.last_seen_at}>{datetime(node.last_seen_at)}</span>
                    <span :if={is_nil(node.last_seen_at)} class="text-muted-foreground">
                      never synced
                    </span>
                  </.table_cell>

                  <.table_cell class="whitespace-nowrap align-middle text-muted-foreground">
                    {datetime(node.inserted_at)}
                  </.table_cell>

                  <.table_cell class="align-middle">
                    <div class="flex items-center justify-end gap-1 whitespace-nowrap">
                      <.button
                        :if={node.status == "active" and node.signing_mode == "legacy"}
                        variant="ghost"
                        size="sm"
                        phx-click="signing_mode"
                        phx-value-id={node.id}
                        phx-value-mode="signed"
                        data-confirm={"Require signed requests from #{node.name}? Do this only after its desktop app has been updated and given its signing secret."}
                        data-confirm-ok="Require signing"
                      >
                        Require signing
                      </.button>

                      <.button
                        :if={node.status == "active"}
                        variant="ghost"
                        size="sm"
                        phx-click="rotate"
                        phx-value-id={node.id}
                        data-confirm={"Issue new credentials for #{node.name}? The current ones keep working for 24 hours."}
                        data-confirm-ok="Rotate credentials"
                      >
                        Rotate credentials
                      </.button>

                      <.button
                        :if={node.status == "active" and not node.sync_paused}
                        variant="ghost"
                        size="sm"
                        phx-click="pause"
                        phx-value-id={node.id}
                        data-confirm={"Pause #{node.name}? It stops sending until you turn it back on. Its credentials are untouched and it keeps billing on its own."}
                        data-confirm-ok="Pause"
                      >
                        Pause syncing
                      </.button>

                      <.button
                        :if={node.status == "active" and node.sync_paused}
                        variant="ghost"
                        size="sm"
                        phx-click="resume"
                        phx-value-id={node.id}
                      >
                        Resume syncing
                      </.button>

                      <.button
                        :if={node.status == "active"}
                        variant="ghost"
                        size="sm"
                        phx-click="revoke"
                        phx-value-id={node.id}
                        data-confirm={"Revoke #{node.name}? Its token stops working immediately."}
                        data-confirm-tone="danger"
                        data-confirm-ok="Revoke"
                      >
                        Revoke
                      </.button>

                      <.button
                        :if={node.status == "revoked"}
                        variant="ghost"
                        size="sm"
                        phx-click="reinstate"
                        phx-value-id={node.id}
                      >
                        Reinstate
                      </.button>
                    </div>
                  </.table_cell>
                </.table_row>
              </.table_body>
            </.table>
          </div>

          <.empty_state
            :if={@nodes == []}
            icon="hero-server-stack"
            title="No desks registered"
            message="Register a node to give a billing desk a sync token."
          >
            Until a desk is registered and holds a token, nothing can push data into
            this account — every ingest request is rejected.
          </.empty_state>
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :node, :map, required: true
  attr :credentials, :map, required: true

  defp issued_token_panel(assigns) do
    ~H"""
    <section
      id="issued-token"
      class="rounded-md border border-primary/40 bg-accent px-5 py-4"
      phx-mounted={JS.focus_first()}
    >
      <div class="flex items-start justify-between gap-4">
        <div>
          <h2 class="text-sm font-semibold">Credentials for {@node.name}</h2>

          <p class="mt-1 text-sm text-muted-foreground">
            Enter both into the desk's sync settings now. They are not stored readably
            and cannot be shown again — if they are lost, rotate the desk's credentials.
          </p>
        </div>
        <.button variant="ghost" size="sm" phx-click="dismiss_token">Done</.button>
      </div>

      <p class="mt-4 text-xs text-tertiary-foreground">API token</p>

      <p
        id="issued-token-value"
        class="mt-1 overflow-x-auto rounded border border-border bg-background px-3 py-2 font-mono text-sm select-all"
      >
        {@credentials.token}
      </p>

      <p class="mt-3 text-xs text-tertiary-foreground">Signing secret</p>

      <p
        id="issued-secret-value"
        class="mt-1 overflow-x-auto rounded border border-border bg-background px-3 py-2 font-mono text-sm select-all"
      >
        {@credentials.signing_secret}
      </p>
    </section>
    """
  end

  attr :form, :map, required: true

  defp registration_form(assigns) do
    ~H"""
    <section>
      <.section_heading
        title="Register a node"
        description="The name is what the desk reports as, and what its invoices are filed under — usually the till it runs on."
      />
      <.form
        for={@form}
        id="node-registration"
        phx-change="validate"
        phx-submit="register"
        class="flex flex-wrap items-start gap-3"
      >
        <.form_item class="min-w-64 flex-1">
          <.form_label field={@form[:name]}>Name</.form_label>

          <.form_control>
            <.input
              field={@form[:name]}
              type="text"
              placeholder="POS-03"
              autocomplete="off"
              phx-mounted={JS.focus()}
            />
          </.form_control>
          <.form_message field={@form[:name]} />
        </.form_item>

        <div class="flex gap-2 pt-7">
          <.button phx-disable-with="Registering…">Register</.button>
          <.button type="button" variant="ghost" phx-click="cancel_registration">Cancel</.button>
        </div>
      </.form>
    </section>
    """
  end
end
