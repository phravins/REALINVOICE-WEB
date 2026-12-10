defmodule RealinvoiceCloudWeb.Offline.OfflineController do
  @moduledoc """
  `GET /offline` — the offline app's shell (see docs/OFFLINE.md).

  The service worker keeps this page and answers with it whenever a page
  cannot be fetched for want of a network. It holds **no data**: everything it
  shows is read by `assets/js/offline.js` from this device's own IndexedDB
  copy, which only a signed-in session fills and signing out erases. That is
  why it needs no login, and why it can be cached when signed-in pages never
  are.
  """
  use RealinvoiceCloudWeb, :controller

  def show(conn, _params) do
    conn
    |> put_root_layout(false)
    |> put_layout(false)
    |> put_resp_header("cache-control", "no-cache")
    |> render(:show)
  end
end
