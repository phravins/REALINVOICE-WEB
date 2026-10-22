defmodule RealinvoiceCloudWeb.Plugs.ContentSecurityPolicy do
  @moduledoc """
  Sets the Content-Security-Policy for every page.

  The point is containment: if text someone typed ever did reach a page as
  markup, the browser would still refuse to run it. Scripts load only from this
  origin; the one inline script (the theme bootstrap in `root.html.heex`) is
  allowed by a nonce that is fresh on every response, assigned as
  `@csp_nonce`. Styles allow inline because LiveView's JS transitions and
  SaladUI set `style` attributes; they cannot run code.

  Runs after `put_secure_browser_headers`, replacing its minimal default.
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    nonce = 18 |> :crypto.strong_rand_bytes() |> Base.encode64()

    conn
    |> assign(:csp_nonce, nonce)
    |> put_resp_header("content-security-policy", policy(nonce))
  end

  defp policy(nonce) do
    Enum.join(
      [
        "default-src 'self'",
        "script-src 'self' 'nonce-#{nonce}'",
        "style-src 'self' 'unsafe-inline'",
        # blob: is the preview of a photo being uploaded.
        "img-src 'self' data: blob:",
        "font-src 'self'",
        "connect-src 'self'",
        "object-src 'none'",
        "base-uri 'self'",
        "form-action 'self'",
        "frame-ancestors 'none'"
      ],
      "; "
    )
  end
end
