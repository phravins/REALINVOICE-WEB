defmodule RealinvoiceCloudWeb.SettingsLive do
  @moduledoc """
  Back-office settings, one topic per tab (`?tab=`), so each can be linked to
  directly — the profile menu's "Account & security" goes straight to its tab.

    * **Profile** — who you are here, with a way into the full profile page
    * **Account & security** — email, role, how you sign in
    * **Appearance** — light, dark, or follow the system
    * **Billing desks** — the nodes allowed to sync (managed by an owner)
    * **About** — what this server is running
  """
  use RealinvoiceCloudWeb, :live_view

  alias RealinvoiceCloud.Accounts
  alias RealinvoiceCloud.Billing
  alias RealinvoiceCloud.Billing.Gst
  alias RealinvoiceCloud.Nodes
  alias RealinvoiceCloudWeb.Banner

  @tabs [
    {"profile", "Profile", "hero-user-circle"},
    {"account", "Account & security", "hero-key"},
    {"appearance", "Appearance", "hero-swatch"},
    {"desks", "Billing desks", "hero-computer-desktop"},
    {"about", "About", "hero-information-circle"}
  ]

  @tab_keys Enum.map(@tabs, &elem(&1, 0))

  @impl true
  def mount(_params, _session, socket) do
    nodes = Nodes.list_nodes()

    {:ok,
     socket
     |> assign(:page_title, "Settings")
     |> assign(:tabs, @tabs)
     |> assign(:node_count, length(nodes))
     |> assign(:active_node_count, Enum.count(nodes, &(&1.status == "active")))
     |> assign(:owner?, socket.assigns.current_scope.user.role == "owner")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in @tab_keys, do: params["tab"], else: "profile"
    {:noreply, assign(socket, :tab, tab)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:settings}
      title="Settings"
      subtitle="Your account, how the back office looks, and what it is connected to"
    >
      <div class="grid max-w-5xl gap-8 md:grid-cols-[13rem_minmax(0,1fr)] md:gap-12">
        <nav
          id="settings-tabs"
          aria-label="Settings sections"
          class="-mx-1 flex gap-1 overflow-x-auto md:mx-0 md:flex-col md:overflow-visible"
        >
          <.link
            :for={{key, label, icon} <- @tabs}
            id={"settings-tab-#{key}"}
            patch={~p"/settings?tab=#{key}"}
            aria-current={@tab == key && "page"}
            data-active={to_string(@tab == key)}
            class={[
              "flex shrink-0 items-center gap-2.5 rounded-md px-3 py-2 text-sm whitespace-nowrap",
              "text-muted-foreground transition-colors hover:bg-accent hover:text-foreground",
              "data-[active=true]:bg-accent data-[active=true]:font-medium data-[active=true]:text-foreground"
            ]}
          >
            <span class={[icon, "size-4 shrink-0"]} /> {label}
          </.link>
        </nav>
        
        <div class="min-w-0">
          <.profile_tab :if={@tab == "profile"} user={@current_scope.user} />
          <.account_tab :if={@tab == "account"} user={@current_scope.user} />
          <.appearance_tab :if={@tab == "appearance"} />
          <.desks_tab
            :if={@tab == "desks"}
            owner?={@owner?}
            node_count={@node_count}
            active_node_count={@active_node_count}
          /> <.about_tab :if={@tab == "about"} />
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :user, :map, required: true

  defp profile_tab(assigns) do
    ~H"""
    <section id="settings-profile">
      <div class="overflow-hidden rounded-xl border border-border">
        <div class="h-24 overflow-hidden">{Phoenix.HTML.raw(Banner.svg(@user))}</div>
        
        <div class="flex flex-col gap-4 px-5 pb-5 sm:flex-row sm:items-end">
          <.user_avatar user={@user} size="lg" class="-mt-8 ring-4 ring-background" />
          <div class="min-w-0 flex-1">
            <p class="truncate text-base font-semibold">{Accounts.display_name(@user)}</p>
            
            <p class="truncate text-sm text-muted-foreground">
              {@user.job_title || @user.email}
            </p>
          </div>
          
          <div class="flex gap-2">
            <.link navigate={~p"/profile"}>
              <.button variant="outline" size="sm">View profile</.button>
            </.link>
            
            <.link navigate={~p"/profile/edit"}>
              <.button size="sm">Edit profile</.button>
            </.link>
          </div>
        </div>
      </div>
      
      <.detail_list class="mt-8">
        <:row label="Name">{@user.name || "—"}</:row>
        
        <:row label="Job title">{@user.job_title || "—"}</:row>
        
        <:row label="Phone">{@user.phone || "—"}</:row>
        
        <:row label="Photo">
          {if @user.avatar_path, do: "Uploaded", else: "Initials (no photo yet)"}
        </:row>
      </.detail_list>
    </section>
    """
  end

  attr :user, :map, required: true

  defp account_tab(assigns) do
    ~H"""
    <section id="settings-account" class="space-y-10">
      <div>
        <.section_heading
          title="Account"
          description="The staff account you are signed in with. Back-office accounts are separate from the cashier logins on each billing desk."
        />
        <.detail_list>
          <:row label="Email">{@user.email}</:row>
          
          <:row label="Role">
            <span class="capitalize">{@user.role}</span>
            <span class="ml-2 text-muted-foreground">{role_description(@user.role)}</span>
          </:row>
          
          <:row label="Confirmed">{datetime(@user.confirmed_at)}</:row>
          
          <:row label="Account created">{datetime(@user.inserted_at)}</:row>
        </.detail_list>
      </div>
      
      <div>
        <.section_heading
          title="Signing in"
          description="Five failed attempts on an email, or twenty from one address, pause sign-ins for fifteen minutes."
        />
        <.detail_list>
          <:row label="Password">
            <span class="inline-flex items-center gap-1.5">
              <.icon name="hero-check-circle" class="size-4 text-muted-foreground" /> Enabled
            </span>
          </:row>
          
          <:row label="Email link">
            <span class="inline-flex items-center gap-1.5">
              <.icon name="hero-check-circle" class="size-4 text-muted-foreground" />
              One-time sign-in links sent to {@user.email}
            </span>
          </:row>
        </.detail_list>
        
        <div class="mt-5 flex flex-wrap gap-2">
          <.link navigate={~p"/users/settings"}>
            <.button variant="outline" size="sm">Change email or password</.button>
          </.link>
          
          <.link href={~p"/users/log-out"} method="delete">
            <.button variant="ghost" size="sm">Log out</.button>
          </.link>
        </div>
      </div>
    </section>
    """
  end

  defp appearance_tab(assigns) do
    ~H"""
    <section id="settings-appearance">
      <.section_heading
        title="Theme"
        description="Remembered on this browser. System follows your device's light or dark setting."
      />
      <div class="grid gap-3 sm:grid-cols-3">
        <.theme_option
          theme="light"
          label="Light"
          selected="[html[data-theme-source=user][data-theme=light]_&]:border-primary [html[data-theme-source=user][data-theme=light]_&]:ring-1 [html[data-theme-source=user][data-theme=light]_&]:ring-primary"
        />
        <.theme_option
          theme="dark"
          label="Dark"
          selected="[html[data-theme-source=user][data-theme=dark]_&]:border-primary [html[data-theme-source=user][data-theme=dark]_&]:ring-1 [html[data-theme-source=user][data-theme=dark]_&]:ring-primary"
        />
        <.theme_option
          theme="system"
          label="System"
          selected="[html[data-theme-source=system]_&]:border-primary [html[data-theme-source=system]_&]:ring-1 [html[data-theme-source=system]_&]:ring-primary"
        />
      </div>
    </section>
    """
  end

  # The selected look is driven by CSS from the attributes the theme script puts
  # on <html>, because the choice lives in the browser, not on the server.
  attr :theme, :string, required: true
  attr :label, :string, required: true
  attr :selected, :string, required: true

  defp theme_option(assigns) do
    ~H"""
    <button
      type="button"
      id={"theme-#{@theme}"}
      phx-click={JS.dispatch("phx:set-theme")}
      data-phx-theme={@theme}
      class={[
        "group rounded-lg border border-border p-2 text-left transition hover:border-foreground/30",
        @selected
      ]}
    >
      <span class={[
        "block h-20 overflow-hidden rounded-md border border-border",
        @theme == "light" && "bg-swatch-light",
        @theme == "dark" && "bg-swatch-dark",
        @theme == "system" && "bg-linear-to-r from-swatch-light from-50% to-swatch-dark to-50%"
      ]}>
        <span class="m-2 block h-2 w-1/2 rounded-full bg-primary/70" />
        <span class="m-2 block h-2 w-3/4 rounded-full bg-swatch-ink/50" />
        <span class="m-2 block h-2 w-2/3 rounded-full bg-swatch-ink/50" />
      </span>
       <span class="mt-2 block px-1 text-sm font-medium">{@label}</span>
    </button>
    """
  end

  attr :owner?, :boolean, required: true
  attr :node_count, :integer, required: true
  attr :active_node_count, :integer, required: true

  defp desks_tab(assigns) do
    ~H"""
    <section id="settings-desks">
      <.section_heading
        title="Nodes"
        description="The billing desks allowed to sync into this account, and the tokens they use."
      />
      <.detail_list>
        <:row label="Registered desks">
          {@node_count} {if @node_count == 1, do: "desk", else: "desks"}
        </:row>
        
        <:row label="Able to sync">{@active_node_count} active</:row>
        
        <:row label="Office desk">
          <.badge variant="secondary">{Billing.cloud_desk()}</.badge>
           <span class="ml-2 text-muted-foreground">for invoices raised here</span>
        </:row>
      </.detail_list>
      
      <div class="mt-5">
        <.link :if={@owner?} navigate={~p"/nodes"}>
          <.button variant="outline" size="sm">Manage nodes</.button>
        </.link>
        
        <p :if={!@owner?} class="text-sm text-muted-foreground">
          Only an owner can register or revoke a billing desk.
        </p>
      </div>
    </section>
    """
  end

  defp about_tab(assigns) do
    assigns =
      assigns
      |> assign(:version, Application.spec(:realinvoice_cloud, :vsn) |> to_string())
      |> assign(:home_state, Gst.home_state())

    ~H"""
    <section id="settings-about">
      <.section_heading title="About this server" />
      <.detail_list>
        <:row label="Application">RealInvoice Cloud — back office</:row>
        
        <:row label="Version">{@version}</:row>
        
        <:row label="GST home state">{@home_state}</:row>
        
        <:row label="Sync endpoint"><code class="text-xs">POST /api/sync/ingest</code></:row>
      </.detail_list>
    </section>
    """
  end

  defp role_description("owner"), do: "— full access to this account"
  defp role_description(_), do: "— back-office staff"
end
