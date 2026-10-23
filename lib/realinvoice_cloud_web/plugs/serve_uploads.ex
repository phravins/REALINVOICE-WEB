defmodule RealinvoiceCloudWeb.Plugs.ServeUploads do
  @moduledoc """
  Serves people's uploads from `RealinvoiceCloudWeb.Uploads.uploads_dir/0`.

  Mounted in the router with `forward "/uploads"`, behind
  `:require_authenticated_user`: staff photos are for staff, so a signed-out
  visitor who knows (or guesses) a file name gets the login redirect, not the
  picture. That is also why uploads are not one of `static_paths/0`, which the
  endpoint serves to anyone before a session is even read.

  The directory is read at runtime, so production can point `:uploads_dir` at
  persistent storage without a second static mount.

  An upload is something a person handed us, served from our own origin, so
  every response carries `x-content-type-options: nosniff` and a
  `content-security-policy` of `default-src 'none'; sandbox`: even a file that
  slipped past the image check could never run as a page with this site's
  cookies. Path traversal is `Plug.Static`'s to refuse, and it does.
  """
  @behaviour Plug

  import Plug.Conn

  alias RealinvoiceCloudWeb.Uploads

  @headers %{
    "x-content-type-options" => "nosniff",
    "content-security-policy" => "default-src 'none'; sandbox",
    "cache-control" => "private, max-age=31536000, immutable"
  }

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    static = Plug.Static.init(at: "/", from: Uploads.uploads_dir(), headers: @headers)

    case Plug.Static.call(conn, static) do
      %Plug.Conn{halted: true} = served -> served
      missed -> missed |> send_resp(404, "Not Found") |> halt()
    end
  end
end
