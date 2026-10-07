defmodule RealinvoiceCloudWeb.SettingsShell do
  @moduledoc """
  The frame every settings page shares: the app layout plus the settings tab
  list, showing only the tabs the signed-in role may open.
  """
  use RealinvoiceCloudWeb, :html

  @tabs [
    {:profile, "Profile", "hero-user-circle", "/settings?tab=profile", nil},
    {:account, "Account & security", "hero-key", "/settings?tab=account", nil},
    {:appearance, "Appearance", "hero-swatch", "/settings?tab=appearance", nil},
    {:company, "Company", "hero-building-office-2", "/settings/company", :manage_company},
    {:numbering, "Numbering", "hero-hashtag", "/settings/numbering", :manage_company},
    {:periods, "Years & locking", "hero-lock-closed", "/settings/periods", :lock_period},
    {:users, "Users & roles", "hero-user-group", "/settings/users", :manage_users},
    {:audit, "Audit log", "hero-clipboard-document-list", "/settings/audit", :view_audit},
    {:backup, "Backup", "hero-archive-box-arrow-down", "/settings/backup", :backup},
    {:desks, "Billing desks", "hero-computer-desktop", "/settings?tab=desks", nil},
    {:about, "About", "hero-information-circle", "/settings?tab=about", nil}
  ]

  attr :flash, :map, required: true
  attr :current_scope, :map, required: true
  attr :tab, :atom, required: true
  attr :subtitle, :string, default: nil
  slot :inner_block, required: true

  def shell(assigns) do
    assigns =
      assign(
        assigns,
        :tabs,
        Enum.filter(@tabs, fn {_, _, _, _, perm} ->
          is_nil(perm) or can?(assigns.current_scope, perm)
        end)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:settings}
      title="Settings"
      subtitle={@subtitle || "Your account, the business, and who can do what"}
    >
      <div class="grid max-w-6xl gap-8 md:grid-cols-[12rem_minmax(0,1fr)] md:gap-10">
        <nav
          id="settings-tabs"
          aria-label="Settings sections"
          class="-mx-1 flex gap-1 overflow-x-auto md:mx-0 md:flex-col md:overflow-visible"
        >
          <.link
            :for={{key, label, icon, path, _perm} <- @tabs}
            id={"settings-tab-#{key}"}
            navigate={path}
            aria-current={@tab == key && "page"}
            data-active={to_string(@tab == key)}
            class={[
              "flex shrink-0 items-center gap-2.5 rounded-md px-3 py-1.5 text-sm whitespace-nowrap",
              "text-muted-foreground transition-colors hover:bg-accent hover:text-foreground",
              "data-[active=true]:bg-accent data-[active=true]:font-medium data-[active=true]:text-foreground"
            ]}
          >
            <span class={[icon, "size-4 shrink-0"]} />
            {label}
          </.link>
        </nav>

        <div class="min-w-0">{render_slot(@inner_block)}</div>
      </div>
    </Layouts.app>
    """
  end
end
