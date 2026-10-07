import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :realinvoice_cloud, RealinvoiceCloud.Repo,
  username: System.get_env("PGUSER", "postgres"),
  password: System.get_env("PGPASSWORD", "postgres"),
  hostname: System.get_env("PGHOST", "localhost"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  database: "realinvoice_cloud_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "V/BofrxQAgI7zl3Fre77yKF72DYkywedVYgnfCv/u9OtarnqZsHM/LtPbdOvgtlS",
  server: false

# In test we don't send emails
config :realinvoice_cloud, RealinvoiceCloud.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Uploaded files go to a throwaway directory rather than priv/static.
config :realinvoice_cloud,
       :uploads_dir,
       Path.join(System.tmp_dir!(), "realinvoice_cloud_test_uploads")

# The dashboard coalesces live refreshes in production; tests render straight
# after a broadcast, so they redraw synchronously.
config :realinvoice_cloud, :dashboard_refresh_ms, 0
