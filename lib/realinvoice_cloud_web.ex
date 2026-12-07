defmodule RealinvoiceCloudWeb do
  @moduledoc """
  The entrypoint for defining your web interface, such
  as controllers, components, channels, and so on.

  This can be used in your application as:

      use RealinvoiceCloudWeb, :controller
      use RealinvoiceCloudWeb, :html

  The definitions below will be executed for every controller,
  component, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define additional modules and import
  those modules here.
  """

  def static_paths, do: ~w(assets fonts images robots.txt)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html, :json]

      use Gettext, backend: RealinvoiceCloudWeb.Gettext

      import Plug.Conn

      unquote(verified_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      use Gettext, backend: RealinvoiceCloudWeb.Gettext

      import Phoenix.HTML
      # Icons only: buttons, inputs, tables, forms and badges are the TransAcct
      # kit's, drawn by CoreComponents with SaladUI-compatible attributes.
      import SaladUI.Icon
      # The current shell's sidebar and account menu, until they are replaced.
      import SaladUI.Sidebar
      import SaladUI.DropdownMenu
      import RealinvoiceCloudWeb.CoreComponents
      import RealinvoiceCloudWeb.Paging, only: [pager: 1]
      import RealinvoiceCloudWeb.Format
      import RealinvoiceCloudWeb.Authorization

      alias Phoenix.LiveView.JS
      alias RealinvoiceCloudWeb.Layouts

      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: RealinvoiceCloudWeb.Endpoint,
        router: RealinvoiceCloudWeb.Router,
        statics: RealinvoiceCloudWeb.static_paths()
    end
  end

  @doc """
  When used, dispatch to the appropriate controller/live_view/etc.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
