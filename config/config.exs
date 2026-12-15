import Config

config :realinvoice_cloud, :scopes,
  user: [
    default: true,
    module: RealinvoiceCloud.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: RealinvoiceCloud.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :realinvoice_cloud,
  ecto_repos: [RealinvoiceCloud.Repo],
  generators: [timestamp_type: :utc_datetime]

config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: RealinvoiceCloudWeb.ErrorHTML, json: RealinvoiceCloudWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: RealinvoiceCloud.PubSub,
  live_view: [signing_salt: "eUTWrN51"]

config :phoenix_live_view, root_tag_attribute: "phx-r"

config :realinvoice_cloud, RealinvoiceCloud.Mailer, adapter: Swoosh.Adapters.Local

config :esbuild,
  version: "0.25.4",
  realinvoice_cloud: [
    args:
      ~w(js/app.js js/theme.js js/offline.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ],
  # The service worker is served from the site root (/sw.js) so that it can
  # control every page; see docs/OFFLINE.md.
  realinvoice_cloud_sw: [
    args: ~w(js/sw.js --bundle --target=es2022 --outfile=../priv/static/sw.js),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :tailwind,
  version: "4.3.0",
  realinvoice_cloud: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Sliding-window limits on failed staff sign-ins (see Accounts.LoginThrottle).
config :realinvoice_cloud, RealinvoiceCloud.Accounts.LoginThrottle,
  max_failures_per_email: 5,
  max_failures_per_ip: 20,
  window_minutes: 15,
  retention_hours: 24

# Desk sync: clock skew allowed on signed requests, how long a nonce is
# remembered (must exceed twice the skew), and per-minute request limits.
config :realinvoice_cloud, RealinvoiceCloud.Connectivity,
  signature_skew_seconds: 300,
  nonce_ttl_seconds: 900,
  requests_per_minute: 120,
  auth_failures_per_minute: 30,
  rotation_grace_hours: 24,
  require_https: false

config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :json_library, Jason

# Request parameters whose values never reach the logs: credentials (passwords,
# sign-in tokens, sync signatures), tax identifiers, and a desk's sync rows,
# which carry customer names, GSTINs and phone numbers. Phoenix matches these
# as substrings of the key, so "token" covers `user[token]`.
config :phoenix,
       :filter_parameters,
       ~w(password token secret signature authorization gstin pan rows ops)

import_config "#{config_env()}.exs"
