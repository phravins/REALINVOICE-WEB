defmodule RealinvoiceCloudWeb.Offline.OfflineApiController do
  @moduledoc """
  The offline app's API, used by the signed-in browser (see docs/OFFLINE.md).

    * `GET /app/offline/session` — who is signed in, what they may do, the
      business details the offline screens need, and a fresh CSRF token (the
      cached offline page cannot carry one).
    * `GET /app/offline/snapshot?since=<ms>` — what this browser should hold,
      filtered by role (`RealinvoiceCloud.Offline.snapshot/2`).
    * `POST /app/offline/push` — the outbox, replayed through the office
      context functions (`RealinvoiceCloud.Offline.apply_ops/2`).

  Session-authenticated and CSRF-protected like any other office request. Every
  role may call it (`:view_dashboard`); what each role receives and may write
  is decided per dataset and per operation, and every write is authorised again
  by the context function it runs.
  """
  use RealinvoiceCloudWeb, :controller

  alias RealinvoiceCloud.Offline

  plug RealinvoiceCloudWeb.Plugs.RequirePermission, :view_dashboard

  def session(conn, _params) do
    scope = conn.assigns.current_scope

    conn
    |> no_store()
    |> json(Map.put(Offline.session(scope), :csrf_token, get_csrf_token()))
  end

  def snapshot(conn, params) do
    since =
      case Integer.parse(to_string(params["since"] || "0")) do
        {n, ""} when n >= 0 -> n
        _ -> 0
      end

    conn
    |> no_store()
    |> json(Offline.snapshot(conn.assigns.current_scope, since))
  end

  def push(conn, params) do
    case Offline.apply_ops(conn.assigns.current_scope, params["ops"]) do
      {:ok, results} ->
        conn |> no_store() |> json(%{results: results})

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "invalid_push", detail: reason})
    end
  end

  # Business data must not be kept by any cache between here and the browser;
  # the browser keeps its own copy, in IndexedDB, under its own rules.
  defp no_store(conn), do: put_resp_header(conn, "cache-control", "no-store")
end
