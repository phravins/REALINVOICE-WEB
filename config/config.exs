# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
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

# Configure the endpoint
config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: RealinvoiceCloudWeb.ErrorHTML, json: RealinvoiceCloudWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: RealinvoiceCloud.PubSub,
  live_view: [signing_salt: "eUTWrN51"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :realinvoice_cloud, RealinvoiceCloud.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  realinvoice_cloud: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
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

# Staff login rate limiting. Two independent sliding-window limits; see
# RealinvoiceCloud.Accounts.LoginThrottle for why these are rows in Postgres
# rather than counters in memory.
config :realinvoice_cloud, RealinvoiceCloud.Accounts.LoginThrottle,
  max_failures_per_email: 5,
  max_failures_per_ip: 20,
  window_minutes: 15,
  retention_hours: 24

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Request parameters whose values never reach the logs. Beyond passwords: the
# one-time token in a sign-in link (a working credential until used), and a
# desk's sync rows, which carry customer names, GSTINs and phone numbers.
# Phoenix matches these as substrings of the key, so "token" covers
# `user[token]` and "password" covers `current_password`.
config :phoenix, :filter_parameters, ["password", "token", "secret", "rows"]

# Cookies are sent over HTTPS only where the site is served over HTTPS; see
# config/prod.exs. Read at compile time by the endpoint and RealinvoiceCloudWeb.UserAuth.
config :realinvoice_cloud, :secure_cookies, false

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
