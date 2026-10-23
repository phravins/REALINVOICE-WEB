defmodule RealinvoiceCloudWeb.SettingsShell do
  @moduledoc """
  The frame every settings page shares. The app layout's sidebar switches to
  the settings sections (see `Layouts.app/1`'s `settings_tab`), showing only
  the ones the signed-in role may open, so the page itself is just content.
  """
  use RealinvoiceCloudWeb, :html

  attr :flash, :map, required: true
  attr :current_scope, :map, required: true
  attr :tab, :atom, required: true
  attr :subtitle, :string, default: nil
  slot :inner_block, required: true

  def shell(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={:settings}
      settings_tab={@tab}
      title="Settings"
      subtitle={@subtitle || "Your account, the business, and who can do what"}
    >
      <div class="max-w-4xl min-w-0">{render_slot(@inner_block)}</div>
    </Layouts.app>
    """
  end
end
