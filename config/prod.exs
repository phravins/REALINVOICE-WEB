import Config

config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  cache_static_manifest: "priv/static/cache_manifest.json"

# Browsers are redirected to HTTPS with HSTS. The sync API is not redirected:
# a desk that posts over plain HTTP has already sent its credentials, so it is
# refused outright (see RealinvoiceCloudWeb.Plugs.ApiHttpsOnly).
config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    hsts: true,
    exclude: [paths: ["/api/sync/ingest", "/api/sync/pull"], hosts: ["localhost", "127.0.0.1"]]
  ]

config :realinvoice_cloud, :secure_cookies, true

config :realinvoice_cloud, RealinvoiceCloud.Connectivity,
  signature_skew_seconds: 300,
  nonce_ttl_seconds: 900,
  requests_per_minute: 120,
  auth_failures_per_minute: 30,
  rotation_grace_hours: 24,
  require_https: true

config :swoosh, api_client: Swoosh.ApiClient.Req
config :swoosh, local: false

config :logger, level: :info
