defmodule RealinvoiceCloudWeb.Layouts do
  @moduledoc """
  Layouts for the back office.

  Two shells, both drawn with the TransAcct UI kit so the web back office
  matches the desktop app:

    * `app/1` — the signed-in shell: sidebar (workspace menu, navigation,
      signed-in person), top bar (page title, actions, theme toggle) and the
      page in a bordered panel.
    * `auth/1` — the signed-out shell for the login screens: a card on the
      canvas.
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
  Renders the signed-in application shell (the TransAcct layout): a sidebar with
  the workspace menu, role-filtered navigation and the signed-in person; a top
  bar with the page icon, title, an optional count and actions; and the page
  body in a bordered panel. Below 1024px the sidebar slides in from the left.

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
  attr :count, :any, default: nil, doc: "a record count shown next to the title"
  attr :nav_counts, :map, default: %{}, doc: "badge counts shown next to sidebar items"

  attr :panel, :boolean, default: true, doc: "wrap the body in the bordered panel"

  attr :flush, :boolean,
    default: false,
    doc: "no padding inside the panel, for pages laid out as view bar + table"

  attr :settings_tab, :atom,
    default: nil,
    doc: "on a settings page, the open section; the sidebar then lists the settings sections"

  slot :inner_block, required: true
  slot :actions, doc: "buttons shown on the right of the top bar"

  def app(assigns) do
    scope = assigns[:current_scope]
    settings? = not is_nil(assigns.settings_tab)
    nav = if(settings?, do: filter_nav(@settings_nav, scope), else: nav_for(scope))
    active = if(settings?, do: assigns.settings_tab, else: assigns.active)

    assigns =
      assign(assigns,
        settings?: settings?,
        nav: nav,
        nav_active: active,
        page_icon: page_icon(nav, active)
      )

    ~H"""
    <div id="app-shell" class="app-shell">
      <aside id="main-sidebar" class="sidebar" aria-label="Sidebar">
        <.workspace_menu current_scope={@current_scope} />

        <.link
          :if={@settings?}
          id="settings-back"
          navigate={~p"/"}
          class="nav-item mt-2"
          title="Back to app"
        >
          <.icon name="hero-arrow-left" class="nav-icon" />
          <span class="truncate">Back to app</span>
        </.link>

        <nav
          id={if(@settings?, do: "settings-tabs", else: "app-nav")}
          aria-label={if(@settings?, do: "Settings sections", else: "Main navigation")}
          class="min-h-0 flex-1 overflow-y-auto"
        >
          <div :for={{heading, items} <- @nav}>
            <div :if={heading} class="nav-section">{heading}</div>
            <div :if={!heading} class="h-2"></div>
            <.nav_link
              :for={item <- items}
              item={item}
              active={@nav_active}
              count={@nav_counts[item.key]}
              id={if(@settings?, do: "settings-tab-#{item.key}", else: "nav-#{item.key}")}
            />
          </div>
        </nav>

        <.account_menu current_scope={@current_scope} />
      </aside>
      <div
        class="sidebar-scrim"
        phx-click={JS.remove_class("sidebar-open", to: "#app-shell")}
        aria-hidden="true"
      >
      </div>

      <div class="main-col">
        <header class="topbar">
          <button
            type="button"
            id="sidebar-toggle"
            class="btn btn-icon lg:hidden"
            aria-label="Open menu"
            phx-click={JS.add_class("sidebar-open", to: "#app-shell")}
          >
            <.icon name="hero-bars-3" class="size-5" />
          </button>
          <div class="topbar-title">
            <.icon :if={@page_icon} name={@page_icon} class="size-4 shrink-0 text-ink-3" />
            <div class="min-w-0">
              <div class="flex min-w-0 items-center gap-2">
                <h1 :if={@title}>{@title}</h1>
                <span :if={@count} class="pill">{@count}</span>
              </div>
              <p :if={@subtitle} class="truncate text-xs text-ink-3">{@subtitle}</p>
            </div>
          </div>
          <div class="topbar-actions">
            {render_slot(@actions)}
            <.theme_toggle />
          </div>
        </header>

        <main :if={@panel} id="main" class="panel">
          <div :if={!@flush} class="panel-body">{render_slot(@inner_block)}</div>
          <%= if @flush do %>
            {render_slot(@inner_block)}
          <% end %>
        </main>
        <main :if={!@panel} id="main" class="min-h-0 flex-1 overflow-auto">
          {render_slot(@inner_block)}
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  # The icon of the open page, shown beside its title in the top bar.
  defp page_icon(nav, active) do
    Enum.find_value(nav, fn {_heading, items} ->
      Enum.find_value(items, &(&1.key == active && &1.icon))
    end)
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
  Renders the signed-out shell used by the login screens: the form on a card
  in the middle of the canvas, as on the desktop app's sign-in screen.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :wide, :boolean,
    default: false,
    doc: "a reading column (legal pages) instead of the form column"

  slot :inner_block, required: true

  def auth(assigns) do
    assigns = assign(assigns, :version, app_version())

    ~H"""
    <div class="flex min-h-svh flex-col bg-canvas">
      <header class="flex items-center justify-between gap-4 px-5 py-4 sm:px-8">
        <.link navigate={~p"/users/log-in"} class="flex items-center gap-2">
          <.brand_mark class="size-7" />
          <span class="text-base font-semibold tracking-tight text-ink">RealInvoice</span>
        </.link>

        <div class="flex items-center gap-3">
          <p class="hidden text-xs text-ink-3 sm:block">
            Need access? <span class="font-medium text-ink">Ask your business owner.</span>
          </p>
          <.theme_toggle />
        </div>
      </header>

      <main class={[
        "flex flex-1 justify-center px-4",
        if(@wide, do: "pt-8 pb-16 sm:pt-12", else: "items-center py-10")
      ]}>
        <div class={[
          "card w-full p-6 sm:p-8",
          if(@wide, do: "max-w-2xl", else: "max-w-[24rem]")
        ]}>
          {render_slot(@inner_block)}
        </div>
      </main>

      <footer id="app-version" class="pb-5 text-center text-xs font-semibold text-ink-3">
        v{@version}
      </footer>
    </div>
    <.flash_group flash={@flash} />
    """
  end

  defp app_version, do: to_string(Application.spec(:realinvoice_cloud, :vsn))

  attr :item, :map, required: true
  attr :active, :atom, default: nil
  attr :count, :any, default: nil
  attr :id, :any, default: nil

  defp nav_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@item.path}
      title={@item.label}
      data-active={to_string(@active == @item.key)}
      aria-current={@active == @item.key && "page"}
      class={["nav-item", @active == @item.key && "is-active"]}
    >
      <.icon name={@item.icon} class="nav-icon" />
      <span class="truncate">{@item.label}</span>
      <span
        :if={(@count || 0) > 0}
        id={@id && "#{@id}-count"}
        class="nav-badge"
        aria-label={"#{@count} pending"}
      >
        {@count}
      </span>
    </.link>
    """
  end

  attr :current_scope, :map, default: nil

  # The workspace button at the top of the sidebar: the brand, and a menu of
  # the places that are about the business rather than a register.
  defp workspace_menu(assigns) do
    ~H"""
    <div class="dropdown w-full" id="workspace">
      <button
        type="button"
        id="workspace-btn"
        class="workspace-btn"
        aria-haspopup="menu"
        phx-click={JS.toggle(to: "#workspace-menu", display: "block")}
      >
        <.brand_mark class="size-5" />
        <span class="min-w-0 flex-1 truncate text-left">RealInvoice</span>
        <.icon name="hero-chevron-up-down-mini" class="size-4 text-ink-3" />
      </button>
      <div
        id="workspace-menu"
        class="menu-pop full"
        style="display: none"
        role="menu"
        phx-click-away={JS.hide(to: "#workspace-menu")}
      >
        <div class="menu-label">Back office</div>
        <.link navigate={~p"/"} class="menu-item">
          <.icon name="hero-squares-2x2" /> Dashboard
        </.link>
        <.link :if={@current_scope} navigate={~p"/settings/company"} class="menu-item">
          <.icon name="hero-building-office-2" /> Company profile
        </.link>
        <.link navigate={~p"/settings"} class="menu-item">
          <.icon name="hero-cog-6-tooth" /> Settings
        </.link>
      </div>
    </div>
    """
  end

  attr :current_scope, :map, default: nil

  # The signed-in person at the foot of the sidebar; their menu opens upwards.
  defp account_menu(assigns) do
    ~H"""
    <div :if={@current_scope} id="account-menu" class="dropdown w-full border-t border-line pt-2">
      <button
        type="button"
        id="account-menu-btn"
        class="workspace-btn h-10"
        aria-haspopup="menu"
        aria-label="Account menu"
        phx-click={JS.toggle(to: "#account-menu-pop", display: "block")}
      >
        <.user_avatar user={@current_scope.user} size="sm" />
        <span class="min-w-0 flex-1 text-left leading-tight">
          <span class="block truncate text-ink">
            {RealinvoiceCloud.Accounts.display_name(@current_scope.user)}
          </span>
          <span class="block truncate text-xs font-normal text-ink-3">
            {Permissions.label(@current_scope.user.role)}
          </span>
        </span>
        <.icon name="hero-chevron-up-down-mini" class="size-4 text-ink-3" />
      </button>
      <div
        id="account-menu-pop"
        class="menu-pop full top-auto bottom-full mb-1"
        style="display: none"
        role="menu"
        phx-click-away={JS.hide(to: "#account-menu-pop")}
      >
        <div class="menu-label truncate">{@current_scope.user.email}</div>
        <.menu_link navigate={~p"/profile"} icon="hero-user-circle">Profile</.menu_link>
        <.menu_link navigate={~p"/settings"} icon="hero-cog-6-tooth">Settings</.menu_link>
        <.menu_link navigate={~p"/users/settings"} icon="hero-key">
          Email &amp; password
        </.menu_link>
        <div class="menu-sep"></div>
        <.menu_link
          href={~p"/users/log-out"}
          method="delete"
          icon="hero-arrow-right-start-on-rectangle"
          variant="destructive"
        >
          Log out
        </.menu_link>
      </div>
    </div>
    """
  end

  @doc "A menu entry that is a link (`.menu-item`)."
  attr :icon, :string, default: nil
  attr :variant, :string, values: ~w(default destructive), default: "default"
  attr :rest, :global, include: ~w(navigate patch href method)
  slot :inner_block, required: true

  def menu_link(assigns) do
    ~H"""
    <.link
      role="menuitem"
      class={["menu-item", @variant == "destructive" && "is-danger"]}
      {@rest}
    >
      <.icon :if={@icon} name={@icon} /> {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc """
  Shows the flash group with standard titles and content, as toasts.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} class="toasts" aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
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
      id="theme-toggle"
      class="btn btn-icon"
      phx-click={JS.dispatch("phx:set-theme")}
      data-phx-theme="toggle"
      aria-label="Toggle light or dark theme"
      title="Toggle light or dark theme"
    >
      <.icon name="hero-sun" class="size-4 dark:hidden" />
      <.icon name="hero-moon" class="hidden size-4 dark:block" />
    </button>
    """
  end
end
