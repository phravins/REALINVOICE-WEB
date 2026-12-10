import Config

# Override with the standard PG* variables rather than editing this file, so no
# one's local credentials end up in a commit.
config :realinvoice_cloud, RealinvoiceCloud.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  database: System.get_env("PGDATABASE", "realinvoice_cloud_dev"),
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "h43KyqTAyrJvqRWAbeFpsHNpDfcdHgBxvqe4DWYCBBaV2ipm3tTcz4mMnzyi2SMa",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:realinvoice_cloud, ~w(--sourcemap=inline --watch)]},
    esbuild_sw: {Esbuild, :install_and_run, [:realinvoice_cloud_sw, ~w(--watch)]},
    tailwind: {Tailwind, :install_and_run, [:realinvoice_cloud, ~w(--watch)]}
  ]

config :realinvoice_cloud, dev_routes: true

config :logger, :default_formatter, format: "[$level] $message\n"

config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  debug_heex_annotations: true,
  debug_attributes: true,
  enable_expensive_runtime_checks: true

config :swoosh, :api_client, false
