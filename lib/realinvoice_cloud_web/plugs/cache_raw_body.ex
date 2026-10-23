defmodule RealinvoiceCloudWeb.Plugs.CacheRawBody do
  @moduledoc """
  Keeps the exact request body of sync API calls, because a desk's request
  signature covers the bytes it sent, not the JSON after parsing.

  Only `/api/sync/` requests are kept; every other body is read as usual.
  """

  @doc false
  def read_body(%Plug.Conn{request_path: "/api/sync/" <> _} = conn, opts) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} ->
        {:ok, body, update_in(conn.assigns[:raw_body], &[body | &1 || []])}

      {:more, body, conn} ->
        {:more, body, update_in(conn.assigns[:raw_body], &[body | &1 || []])}

      other ->
        other
    end
  end

  def read_body(conn, opts), do: Plug.Conn.read_body(conn, opts)

  @doc "The full raw body read so far, or an empty binary."
  def raw_body(%Plug.Conn{assigns: %{raw_body: chunks}}),
    do: chunks |> Enum.reverse() |> IO.iodata_to_binary()

  def raw_body(_conn), do: ""
end
