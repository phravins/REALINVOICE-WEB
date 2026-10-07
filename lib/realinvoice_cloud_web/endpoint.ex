defmodule RealinvoiceCloudWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :realinvoice_cloud

  # Signed *and* encrypted, so the cookie's contents cannot be read or altered.
  # `secure` is on in prod, where the app is only served over HTTPS.
  @session_options [
    store: :cookie,
    key: "_realinvoice_key",
    signing_salt: "hsDXkCZd",
    encryption_salt: "q7GgV0dZ",
    same_site: "Lax",
    http_only: true,
    secure: Application.compile_env(:realinvoice_cloud, :secure_cookies, false),
    max_age: 14 * 24 * 60 * 60
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:peer_data, :user_agent, session: @session_options]],
    longpoll: [connect_info: [:peer_data, :user_agent, session: @session_options]]

  plug Plug.Static,
    at: "/",
    from: :realinvoice_cloud,
    gzip: not code_reloading?,
    only: RealinvoiceCloudWeb.static_paths(),
    raise_on_missing_only: code_reloading?

  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :realinvoice_cloud
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  # A desk batch is at most 1,000 rows; 5 MB is ample and caps abuse.
  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    length: 5_000_000,
    body_reader: {RealinvoiceCloudWeb.Plugs.CacheRawBody, :read_body, []},
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug RealinvoiceCloudWeb.Router
end
