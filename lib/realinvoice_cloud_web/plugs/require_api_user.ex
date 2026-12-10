defmodule RealinvoiceCloudWeb.Plugs.RequireApiUser do
  @moduledoc """
  The JSON twin of `UserAuth.require_authenticated_user/2`, for the offline
  app's API (`/app/offline/*`): a request without a signed-in, active user is
  answered `401` with a JSON body rather than redirected to the log-in page,
  because the caller is a script, and a redirect would hand it an HTML page it
  cannot read. The browser treats the 401 as "signed out" and wipes its copy.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    case conn.assigns[:current_scope] do
      %{user: %{active: true}} ->
        conn

      _ ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(401, ~s({"error":"signed_out"}))
        |> halt()
    end
  end
end
