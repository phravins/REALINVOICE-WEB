defmodule RealinvoiceCloudWeb.Layouts do
  @moduledoc """
  Layouts for the back office.

  Two shells, both built from SaladUI components:

    * `app/1` — the signed-in shell: left sidebar nav, top bar with the page
      title, the theme toggle and the account menu.
    * `auth/1` — the signed-out shell for the login screen: a plain centred
      column, no card, no box.
  """
  use RealinvoiceCloudWeb, :html

  embed_templates "layouts/*"

  alias RealinvoiceCloud.Accounts.Permissions

  @nav [
    {nil,
     [
       %{
         key: :dashboard,
         label: "Dashboard",
         path: "/",
         icon: "hero-squares-2x2",
         perm: :view_dashboard
       }
     ]},
    {"Sales",
     [
       %{
         key: :invoices,
         label: "Invoices",
         path: "/invoices",
         icon: "hero-document-text",
         perm: :view_sales
       },
       %{
         key: :receipts,
         label: "Receipts (money in)",
         path: "/receipts",
         icon: "hero-arrow-down-left",
         perm: :view_sales
       },
       %{
         key: :customers,
         label: "Customers",
         path: "/customers",
         icon: "hero-users",
         perm: :view_sales
       }
     ]},
    {"Purchases",
     [
       %{
         key: :bills,
         label: "Purchase bills",
         path: "/bills",
         icon: "hero-inbox-arrow-down",
         perm: :view_purchases
       },
       %{
         key: :payments,
         label: "Payments (money out)",
         path: "/payments",
         icon: "hero-arrow-up-right",
         perm: :view_purchases
       },
       %{
         key: :vendors,
         label: "Vendors",
         path: "/vendors",
         icon: "hero-building-storefront",
         perm: :view_purchases
       }
     ]},
    {"Catalogue",
     [
       %{
         key: :items,
         label: "Items & services",
         path: "/items",
         icon: "hero-cube",
         perm: :view_catalogue
       },
       %{
         key: :categories,
         label: "Expense categories",
         path: "/categories",
         icon: "hero-tag",
         perm: :view_purchases
       }
     ]},
    {"Insights",
     [
       %{
         key: :reports,
         label: "Reports & exports",
         path: "/reports",
         icon: "hero-chart-bar",
         perm: :view_reports
       },
       %{key: :gst, label: "GST", path: "/gst", icon: "hero-receipt-percent", perm: :view_reports}
     ]},
    {"Admin",
     [
       %{
         key: :nodes,
         label: "Billing desks",
         path: "/nodes",
         icon: "hero-server-stack",
         perm: :manage_nodes
       },
       %{
         key: :settings,
         label: "Settings",
         path: "/settings",
         icon: "hero-cog-6-tooth",
         perm: nil
       }
     ]}
  ]

  # Shown in place of @nav while a settings page is open.
  @settings_nav [
    {"Account",
     [
       %{
         key: :profile,
         label: "Profile",
         path: "/settings?tab=profile",
         icon: "hero-user-circle",
         perm: nil
       },
       %{
         key: :account,
         label: "Account & security",
         path: "/settings?tab=account",
         icon: "hero-key",
         perm: nil
       },
       %{
         key: :appearance,
         label: "Appearance",
         path: "/settings?tab=appearance",
         icon: "hero-swatch",
         perm: nil
       }
     ]},
    {"Business",
     [
       %{
         key: :company,
         label: "Company",
         path: "/settings/company",
         icon: "hero-building-office-2",
         perm: :manage_company
       },
       %{
         key: :numbering,
         label: "Numbering",
         path: "/settings/numbering",
         icon: "hero-hashtag",
         perm: :manage_company
       },
       %{
         key: :periods,
         label: "Years & locking",
         path: "/settings/periods",
         icon: "hero-lock-closed",
         perm: :lock_period
       },
       %{
         key: :users,
         label: "Users & roles",
         path: "/settings/users",
         icon: "hero-user-group",
         perm: :manage_users
       },
       %{
         key: :audit,
         label: "Audit log",
         path: "/settings/audit",
         icon: "hero-clipboard-document-list",
         perm: :view_audit
       },
       %{
         key: :backup,
         label: "Backup",
         path: "/settings/backup",
         icon: "hero-archive-box-arrow-down",
         perm: :backup
       }
     ]},
    {"Sync & help",
     [
       %{
         key: :desks,
         label: "Billing desks",
         path: "/settings?tab=desks",
         icon: "hero-computer-desktop",
         perm: nil
       },
       %{
         key: :about,
         label: "About",
         path: "/settings?tab=about",
         icon: "hero-information-circle",
         perm: nil
       }
     ]}
  ]

  @doc """
  Renders the signed-in application shell.

  ## Examples

      <Layouts.app flash={@flash} current_scope={@current_scope} active={:invoices} title="Invoices">
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :active, :atom, default: nil, doc: "the sidebar section to highlight"
  attr :title, :string, default: nil, doc: "the page heading shown in the top bar"
  attr :subtitle, :string, default: nil, doc: "an optional line under the heading"

  attr :settings_tab, :atom,
    default: nil,
    doc: "on a settings page, the open section; the sidebar then lists the settings sections"

  slot :inner_block, required: true
  slot :actions, doc: "buttons shown on the right of the page heading"

  def app(assigns) do
    scope = assigns[:current_scope]
    settings? = not is_nil(assigns.settings_tab)

    assigns =
      assigns
      |> assign(:settings?, settings?)
      |> assign(:nav, if(settings?, do: filter_nav(@settings_nav, scope), else: nav_for(scope)))
      |> assign(:nav_active, if(settings?, do: assigns.settings_tab, else: assigns.active))

    ~H"""
    <%!-- 13rem rather than SaladUI's 16rem: the back office is table-heavy and
    its section labels are short, so the width goes to the data instead. --%>
    <.sidebar_provider style={%{"--sidebar-width": "13rem"}}>
      <%!-- Re-applies the remembered collapsed/expanded state after every
      navigation (assets/js/sidebar_state.js). It sits beside the sidebar
      because SaladUI's sidebar takes no extra attributes such as phx-hook. --%>
      <div id="sidebar-state" phx-hook="SidebarState" hidden></div>
      <.sidebar id="main-sidebar" collapsible="icon" class="border-sidebar-border">
        <%!-- Collapsed, the rail is 48px. SaladUI's sidebar group already
        insets its contents by 8px, so the content area drops its own padding
        and each 32px link sits exactly mid-rail; the header matches. --%>
        <.sidebar_header class="px-3 py-3 group-data-[collapsible=icon]:px-2">
          <.link
            :if={!@settings?}
            navigate={~p"/"}
            class="flex items-center gap-2.5 group-data-[collapsible=icon]:justify-center"
          >
            <.brand_mark class="size-8 transition-transform duration-200 hover:-rotate-3" />

            <span class="flex flex-col group-data-[collapsible=icon]:hidden">
              <span class="text-sm font-semibold leading-tight">RealInvoice</span>
              <span class="text-xs leading-tight text-tertiary-foreground">Back office</span>
            </span>
          </.link>

          <.link
            :if={@settings?}
            id="settings-back"
            navigate={~p"/"}
            title="Back to app"
            class="group/back flex items-center gap-2.5 rounded-md transition-colors group-data-[collapsible=icon]:justify-center"
          >
            <span class="flex size-7 shrink-0 items-center justify-center rounded-md border border-sidebar-border text-muted-foreground transition-colors group-hover/back:bg-sidebar-accent group-hover/back:text-sidebar-accent-foreground">
              <.icon
                name="hero-arrow-left"
                class="size-4 transition-transform group-hover/back:-translate-x-0.5"
              />
            </span>

            <span class="flex flex-col group-data-[collapsible=icon]:hidden">
              <span class="text-sm font-semibold leading-tight">Settings</span>
              <span class="text-xs leading-tight text-tertiary-foreground">Back to app</span>
            </span>
          </.link>
        </.sidebar_header>

        <.sidebar_content
          id={if(@settings?, do: "settings-tabs", else: "app-nav")}
          aria-label={if(@settings?, do: "Settings sections", else: "Main navigation")}
          class="px-2 group-data-[collapsible=icon]:px-0"
        >
          <.sidebar_group :for={{heading, items} <- @nav} class="py-1">
            <div
              :if={heading}
              data-sidebar="group-label"
              class={[
                "flex h-7 shrink-0 items-center px-2 duration-200 ease-linear",
                "text-2xs font-semibold uppercase tracking-wider text-faint-foreground",
                "transition-[margin,opa] group-data-[collapsible=icon]:-mt-7",
                "group-data-[collapsible=icon]:opacity-0"
              ]}
            >
              {heading}
            </div>

            <.sidebar_group_content>
              <.sidebar_menu>
                <.sidebar_menu_item :for={item <- items}>
                  <.nav_link
                    item={item}
                    active={@nav_active}
                    id={@settings? && "settings-tab-#{item.key}"}
                  />
                </.sidebar_menu_item>
              </.sidebar_menu>
            </.sidebar_group_content>
          </.sidebar_group>
        </.sidebar_content>
      </.sidebar>

      <%!-- min-w-0 keeps the main column from being widened past the viewport
      by the scrolling mobile nav's intrinsic width. --%>
      <.sidebar_inset class="min-w-0">
        <%!-- No backdrop-filter on this header: it would become a containing
        block for position:fixed descendants and throw off the account menu. --%>
        <header class="sticky top-0 z-20 flex h-14 shrink-0 items-center gap-3 border-b border-border bg-background px-4 sm:px-6">
          <.sidebar_trigger target="main-sidebar" class="hidden md:inline-flex" />
          <div class="min-w-0 flex-1">
            <h1 :if={@title} class="truncate text-sm font-medium">{@title}</h1>

            <p :if={@subtitle} class="truncate text-xs text-tertiary-foreground">{@subtitle}</p>
          </div>

          <div class="flex items-center gap-1">
            {render_slot(@actions)} <.theme_toggle /> <.account_menu current_scope={@current_scope} />
          </div>
        </header>
        <.mobile_nav nav={@nav} active={@nav_active} settings?={@settings?} />
        <%!-- app-main scopes the compact table density in app.css. --%>
        <div class="app-main flex-1 px-4 py-6 sm:px-6">
          {render_slot(@inner_block)}
        </div>
      </.sidebar_inset>
    </.sidebar_provider>
    <.flash_group flash={@flash} />
    """
  end

  # Only what the role may open is shown; a door that bounces is worse than none.
  defp nav_for(scope), do: filter_nav(@nav, scope)

  defp filter_nav(nav, scope) do
    nav
    |> Enum.map(fn {heading, items} ->
      {heading, Enum.filter(items, &(is_nil(&1.perm) or Permissions.can?(scope, &1.perm)))}
    end)
    |> Enum.reject(fn {_heading, items} -> items == [] end)
  end

  @doc """
  Renders the signed-out shell used by the login screens.

  Deliberately unboxed — the form sits directly on the page background, the same
  treatment the desktop app's login screen uses.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :wide, :boolean,
    default: false,
    doc: "a reading column (legal pages) instead of the form column"

  slot :inner_block, required: true

  def auth(assigns) do
    assigns = assign(assigns, :version, app_version())

    ~H"""
    <div class="flex min-h-svh flex-col bg-background">
      <header class="flex items-center justify-between gap-4 px-5 py-4 sm:px-8">
        <.link navigate={~p"/users/log-in"} class="flex items-center gap-2.5">
          <.brand_mark class="size-8" />
          <span class="text-base font-semibold tracking-tight">RealInvoice</span>
        </.link>

        <div class="flex items-center gap-3">
          <p class="hidden text-xs text-muted-foreground sm:block">
            Need access? <span class="font-medium text-foreground">Ask your business owner.</span>
          </p>
          <.theme_toggle />
        </div>
      </header>

      <main class={[
        "flex flex-1 justify-center px-6",
        if(@wide, do: "pt-8 pb-16 sm:pt-12", else: "items-center py-10")
      ]}>
        <div class={["w-full", if(@wide, do: "max-w-2xl", else: "max-w-[20rem]")]}>
          {render_slot(@inner_block)}
        </div>
      </main>

      <footer id="app-version" class="pb-5 text-center text-xs font-semibold text-muted-foreground">
        v{@version}
      </footer>
    </div>
    <%!-- Top-right here: nothing else is up there to cover, and a "you must
    log in" notice should be the first thing seen on arrival. --%>
    <.flash_group flash={@flash} placement="top" />
    """
  end

  defp app_version, do: to_string(Application.spec(:realinvoice_cloud, :vsn))

  attr :item, :map, required: true
  attr :active, :atom, default: nil
  attr :id, :any, default: nil

  defp nav_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@item.path}
      title={@item.label}
      data-active={to_string(@active == @item.key)}
      aria-current={@active == @item.key && "page"}
      class={[
        "peer/menu-button flex h-8 w-full items-center gap-2.5 overflow-hidden rounded-md p-2",
        "text-left text-sm outline-hidden ring-sidebar-ring transition-colors",
        "hover:bg-sidebar-accent hover:text-sidebar-accent-foreground focus-visible:ring-2",
        "data-[active=true]:bg-sidebar-accent data-[active=true]:font-medium",
        "data-[active=true]:text-sidebar-accent-foreground",
        "group-data-[collapsible=icon]:!size-8 group-data-[collapsible=icon]:!p-0",
        "group-data-[collapsible=icon]:justify-center"
      ]}
    >
      <span class={[
        @item.icon,
        "size-4 shrink-0",
        @active == @item.key && "bg-sidebar-primary"
      ]} /> <span class="truncate group-data-[collapsible=icon]:hidden">{@item.label}</span>
    </.link>
    """
  end

  attr :nav, :list, required: true
  attr :active, :atom, default: nil
  attr :settings?, :boolean, default: false

  defp mobile_nav(assigns) do
    ~H"""
    <nav class="flex gap-1 overflow-x-auto border-b border-border px-4 py-2 md:hidden">
      <.link
        :if={@settings?}
        navigate={~p"/"}
        class="flex shrink-0 items-center gap-1 rounded-md px-2.5 py-1.5 text-xs font-medium text-foreground"
      >
        <.icon name="hero-arrow-left" class="size-3.5" /> Back
      </.link>
      <.link
        :for={item <- Enum.flat_map(@nav, &elem(&1, 1))}
        navigate={item.path}
        data-active={to_string(@active == item.key)}
        class={[
          "shrink-0 rounded-md px-2.5 py-1.5 text-xs text-muted-foreground transition-colors",
          "data-[active=true]:bg-accent data-[active=true]:font-medium data-[active=true]:text-accent-foreground"
        ]}
      >
        {item.label}
      </.link>
    </nav>
    """
  end

  attr :current_scope, :map, default: nil

  defp account_menu(assigns) do
    ~H"""
    <div :if={@current_scope}>
      <.dropdown_menu id="account-menu">
        <.dropdown_menu_trigger
          class="flex size-9 items-center justify-center rounded-md transition-colors hover:bg-accent"
          aria-label="Account menu"
        >
          <.user_avatar user={@current_scope.user} size="sm" />
        </.dropdown_menu_trigger>

        <.dropdown_menu_content align="end" class="w-60">
          <.dropdown_menu_label class="font-normal">
            <span class="block truncate text-sm font-medium">
              {RealinvoiceCloud.Accounts.display_name(@current_scope.user)}
            </span>

            <span class="block truncate text-xs text-muted-foreground">
              {@current_scope.user.email}
            </span>
          </.dropdown_menu_label>
          <.dropdown_menu_separator />
          <.menu_link navigate={~p"/profile"} icon="hero-user-circle">Profile</.menu_link>
          <.menu_link navigate={~p"/settings"} icon="hero-cog-6-tooth">Settings</.menu_link>
          <.menu_link navigate={~p"/users/settings"} icon="hero-key">
            Email &amp; password
          </.menu_link>
          <.dropdown_menu_separator />
          <.menu_link
            href={~p"/users/log-out"}
            method="delete"
            icon="hero-arrow-right-start-on-rectangle"
            variant="destructive"
          >
            Log out
          </.menu_link>
        </.dropdown_menu_content>
      </.dropdown_menu>
    </div>
    """
  end

  # A dropdown menu entry that is itself a link.
  #
  # SaladUI's own dropdown_menu_item/1 renders a <div> and declares only a
  # global :rest, so it can carry neither navigate nor href/method — and
  # its JS only lets a native click through when the item element *is* an anchor
  # (isNativeLinkItem). This renders <.link> directly with SaladUI's
  # data-part="item" contract and item styling, so navigation and the DELETE
  # log-out both work inside the menu.
  attr :icon, :string, default: nil
  attr :variant, :string, values: ~w(default destructive), default: "default"
  attr :rest, :global, include: ~w(navigate patch href method)
  slot :inner_block, required: true

  def menu_link(assigns) do
    ~H"""
    <.link
      data-part="item"
      tabindex="0"
      class={[
        "relative flex cursor-default select-none items-center rounded-xs px-2 py-1.5 text-sm",
        "outline-hidden focus:bg-accent focus:text-accent-foreground",
        @variant == "destructive" &&
          "text-destructive focus:bg-destructive/10 focus:text-destructive dark:focus:bg-destructive/20"
      ]}
      {@rest}
    >
      <span :if={@icon} class={[@icon, "mr-2 size-4 shrink-0"]} /> {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  attr :placement, :string,
    values: ~w(bottom top),
    default: "bottom",
    doc: "which corner of the right edge the notices stack in"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} placement={@placement} />
      <.flash kind={:error} flash={@flash} placement={@placement} />
      <.flash
        placement={@placement}
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        placement={@placement}
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  A single button that flips between the light and dark themes.

  The work happens in `assets/js/theme.js`, loaded synchronously in the head of
  `root.html.heex` so it runs before first paint: the preference survives a
  reload without a flash of the wrong palette and keeps working on dead views
  such as the login page.
  """
  def theme_toggle(assigns) do
    ~H"""
    <button
      type="button"
      class="flex size-9 items-center justify-center rounded-md text-muted-foreground transition-colors hover:bg-accent hover:text-accent-foreground"
      phx-click={JS.dispatch("phx:set-theme")}
      data-phx-theme="toggle"
      aria-label="Toggle light or dark theme"
    >
      <.icon name="hero-sun" class="size-4 dark:hidden" />
      <.icon name="hero-moon" class="hidden size-4 dark:block" />
    </button>
    """
  end
end
