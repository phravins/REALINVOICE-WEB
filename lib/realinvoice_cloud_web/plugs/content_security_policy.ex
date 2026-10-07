defmodule RealinvoiceCloudWeb.Plugs.ContentSecurityPolicy do
  @moduledoc """
  Sets a Content-Security-Policy on every page.

  Scripts come only from this origin (the theme script was moved out of the
  HTML for exactly this reason), the page cannot be framed, and forms post
  only back here. Inline *styles* stay allowed: charts size their bars with
  `style` attributes.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    host = conn.host

    policy =
      Enum.join(
        [
          "default-src 'self'",
          "script-src 'self'",
          "style-src 'self' 'unsafe-inline'",
          "img-src 'self' data: blob:",
          "font-src 'self' data:",
          "connect-src 'self' wss://#{host} ws://#{host}",
          "frame-src 'self'",
          "object-src 'none'",
          "base-uri 'self'",
          "form-action 'self'",
          "frame-ancestors 'none'"
        ],
        "; "
      )

    conn
    |> put_resp_header("content-security-policy", policy)
    |> put_resp_header("referrer-policy", "same-origin")
    |> put_resp_header("permissions-policy", "camera=(), microphone=(), geolocation=()")
  end
end
