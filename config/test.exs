import Config

config :bcrypt_elixir, :log_rounds, 1

config :realinvoice_cloud, RealinvoiceCloud.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  database: "realinvoice_cloud_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "V/BofrxQAgI7zl3Fre77yKF72DYkywedVYgnfCv/u9OtarnqZsHM/LtPbdOvgtlS",
  server: false

config :realinvoice_cloud, RealinvoiceCloud.Mailer, adapter: Swoosh.Adapters.Test
config :swoosh, :api_client, false

config :logger, level: :warning

config :phoenix, :plug_init_mode, :runtime
config :phoenix, sort_verified_routes_query_params: true
config :phoenix_live_view, enable_expensive_runtime_checks: true

config :realinvoice_cloud,
       :uploads_dir,
       Path.join(System.tmp_dir!(), "realinvoice_cloud_test_uploads")

config :realinvoice_cloud,
       :private_uploads_dir,
       Path.join(System.tmp_dir!(), "realinvoice_cloud_test_private")

config :realinvoice_cloud, :sync_vault_key, String.duplicate("t", 32)

# Tests render straight after a broadcast, so the dashboard redraws synchronously.
config :realinvoice_cloud, :dashboard_refresh_ms, 0

# Generous limits so the suite never trips them; the rate-limit tests lower them.
config :realinvoice_cloud, RealinvoiceCloud.Connectivity,
  signature_skew_seconds: 300,
  nonce_ttl_seconds: 900,
  requests_per_minute: 100_000,
  auth_failures_per_minute: 100_000,
  rotation_grace_hours: 24,
  require_https: false
