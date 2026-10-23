defmodule RealinvoiceCloudWeb.Plugs.RequirePermission do
  @moduledoc """
  Halts a controller request with 403 unless the signed-in user's role allows
  the given action. Use after `:require_authenticated_user`:

      plug RealinvoiceCloudWeb.Plugs.RequirePermission, :export
  """
  import Plug.Conn

  alias RealinvoiceCloud.Accounts.Permissions

  def init(action) when is_atom(action), do: action

  def call(conn, action) do
    if Permissions.can?(conn.assigns[:current_scope], action) do
      conn
    else
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(403, "Your role does not allow this.")
      |> halt()
    end
  end
end
