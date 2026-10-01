defmodule RealinvoiceCloudWeb.Uploads do
  @moduledoc """
  Where uploaded files live and how they are served.

  Files are written under `uploads_dir/0` and served by `Plug.Static` at
  `/uploads/…` (see `RealinvoiceCloudWeb.static_paths/0`). By default that is
  the app's own `priv/static/uploads`, which is right for development and a
  single server; a production deployment that replaces its release on each
  deploy needs this pointed at persistent storage, via
  `config :realinvoice_cloud, :uploads_dir, "/var/lib/realinvoice/uploads"` and a
  matching static mount.
  """

  @doc """
  The directory uploads are written to.
  """
  def uploads_dir do
    Application.get_env(:realinvoice_cloud, :uploads_dir) ||
      Application.app_dir(:realinvoice_cloud, "priv/static/uploads")
  end

  @doc """
  Copies an uploaded avatar into place and returns the path a browser requests
  it at. The name carries the user id and a unique number, so a new photo is a
  new URL and no cache ever serves the old one.
  """
  def store_avatar(user_id, tmp_path, original_name) do
    ext = original_name |> Path.extname() |> String.downcase()
    name = "#{user_id}-#{System.unique_integer([:positive])}#{ext}"
    dir = Path.join(uploads_dir(), "avatars")

    File.mkdir_p!(dir)
    File.cp!(tmp_path, Path.join(dir, name))

    "/uploads/avatars/" <> name
  end

  @doc """
  Removes a previously stored avatar. Best effort: a file already gone is fine.
  Only paths this module handed out are touched.
  """
  def delete_avatar("/uploads/avatars/" <> name) do
    if Path.basename(name) == name do
      _ = File.rm(Path.join([uploads_dir(), "avatars", name]))
    end

    :ok
  end

  def delete_avatar(_path), do: :ok
end
