import Config

if System.get_env("PHX_SERVER") do
  config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint, server: true
end

config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# First-run defaults for the company profile; once the owner saves the profile
# in Settings → Company, the database copy is used instead.
config :realinvoice_cloud,
  invoice_pdf_browser: System.get_env("INVOICE_PDF_BROWSER"),
  invoice_issuer: [
    name: System.get_env("INVOICE_BUSINESS_NAME", "RealInvoice"),
    address: System.get_env("INVOICE_BUSINESS_ADDRESS"),
    gstin: System.get_env("INVOICE_BUSINESS_GSTIN"),
    state: System.get_env("INVOICE_BUSINESS_STATE"),
    email: System.get_env("INVOICE_BUSINESS_EMAIL"),
    phone: System.get_env("INVOICE_BUSINESS_PHONE")
  ]

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise "environment variable DATABASE_URL is missing (ecto://USER:PASS@HOST/DATABASE)"

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  database_ssl =
    case {System.get_env("DATABASE_SSL"), System.get_env("DATABASE_SSL_CA_FILE")} do
      {flag, _} when flag not in ~w(true 1) -> false
      {_, nil} -> [verify: :verify_none]
      {_, ca_file} -> [verify: :verify_peer, cacertfile: ca_file]
    end

  config :realinvoice_cloud, RealinvoiceCloud.Repo,
    url: database_url,
    ssl: database_ssl,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "environment variable SECRET_KEY_BASE is missing (generate one with mix phx.gen.secret)"

  host = System.get_env("PHX_HOST") || "example.com"

  config :realinvoice_cloud, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :realinvoice_cloud, RealinvoiceCloudWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}],
    secret_key_base: secret_key_base

  # Encrypts each desk's request-signing secret at rest. 32+ bytes; when unset
  # a key is derived from SECRET_KEY_BASE, so rotating that rotates this too.
  if vault_key = System.get_env("SYNC_VAULT_KEY") do
    config :realinvoice_cloud, :sync_vault_key, vault_key
  end

  # Purchase-bill attachments. Must be persistent storage outside the release.
  config :realinvoice_cloud,
         :private_uploads_dir,
         System.get_env("PRIVATE_UPLOADS_DIR") || "/var/lib/realinvoice/private"

  if uploads_dir = System.get_env("UPLOADS_DIR") do
    config :realinvoice_cloud, :uploads_dir, uploads_dir
  end
end
