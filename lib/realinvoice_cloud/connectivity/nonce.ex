defmodule RealinvoiceCloud.Connectivity.Nonce do
  @moduledoc """
  Remembers each signed request's nonce per desk, so a captured request
  replayed within the timestamp window is refused. The unique index on
  `(node_id, nonce)` is the referee, so this holds across servers too.
  """
  use Ecto.Schema

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Repo

  schema "sync_nonces" do
    field :node_id, :id
    field :nonce, :string

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "`:ok` the first time a nonce is seen for a desk, `{:error, :replayed}` after."
  def claim(node_id, nonce) do
    maybe_purge()

    %__MODULE__{node_id: node_id, nonce: nonce}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:node_id, :nonce])
    |> Repo.insert()
    |> case do
      {:ok, _} -> :ok
      {:error, _} -> {:error, :replayed}
    end
  end

  # Nonces only matter while their timestamp could still be accepted.
  defp maybe_purge do
    if :rand.uniform(50) == 1 do
      ttl =
        :realinvoice_cloud
        |> Application.get_env(RealinvoiceCloud.Connectivity, [])
        |> Keyword.get(:nonce_ttl_seconds, 900)

      cutoff = DateTime.add(DateTime.utc_now(:second), -ttl)
      Repo.delete_all(from n in __MODULE__, where: n.inserted_at < ^cutoff)
    end

    :ok
  end
end
