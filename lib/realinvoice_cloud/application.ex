defmodule RealinvoiceCloud.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      TwMerge.Cache,
      RealinvoiceCloudWeb.Telemetry,
      RealinvoiceCloud.Repo,
      {DNSCluster, query: Application.get_env(:realinvoice_cloud, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: RealinvoiceCloud.PubSub},
      RealinvoiceCloud.Connectivity.RateLimiter,
      RealinvoiceCloudWeb.Endpoint
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: RealinvoiceCloud.Supervisor)
  end

  @impl true
  def config_change(changed, _new, removed) do
    RealinvoiceCloudWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
