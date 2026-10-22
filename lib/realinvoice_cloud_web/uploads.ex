defmodule RealinvoiceCloudWeb.Uploads do
  @moduledoc """
  Where uploaded files live and how they are served.

  Files are written under `uploads_dir/0` and served at `/uploads/…` to
  signed-in staff only, by `RealinvoiceCloudWeb.Plugs.ServeUploads`. By default
  that is the app's own `priv/uploads` — deliberately outside `priv/static`,
  which is public — which is right for development and a single server; a
  production deployment that replaces its release on each
  deploy needs this pointed at persistent storage, via
  `config :realinvoice_cloud, :uploads_dir, "/var/lib/realinvoice/uploads"`.
  """

  @doc """
  The directory uploads are written to.
  """
  def uploads_dir do
    Application.get_env(:realinvoice_cloud, :uploads_dir) ||
      Application.app_dir(:realinvoice_cloud, "priv/uploads")
  end

  @doc """
  Copies an uploaded avatar into place and returns `{:ok, path}`, the path a
  browser requests it at, or `{:error, :not_an_image}`.

  The file has to *be* a JPEG, PNG or WebP — judged by its first bytes, not by
  the name or type the browser claimed, both of which the uploader controls —
  and it is stored with the extension of what it actually is. The name is
  random, so one person's photo URL says nothing about anyone else's, and a new
  photo is a new URL that no cache can confuse with the old one.
  """
  def store_avatar(user_id, tmp_path, _original_name) do
    with {:ok, ext} <- image_extension(tmp_path) do
      name = "#{user_id}-#{random_name()}#{ext}"
      dir = Path.join(uploads_dir(), "avatars")

      File.mkdir_p!(dir)
      File.cp!(tmp_path, Path.join(dir, name))

      {:ok, "/uploads/avatars/" <> name}
    end
  end

  defp image_extension(path) do
    header =
      case File.open(path, [:read, :binary], &IO.binread(&1, 12)) do
        {:ok, bytes} when is_binary(bytes) -> bytes
        _unreadable -> ""
      end

    case header do
      <<0xFF, 0xD8, 0xFF, _::binary>> -> {:ok, ".jpg"}
      <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>> -> {:ok, ".png"}
      <<"RIFF", _size::binary-size(4), "WEBP", _::binary>> -> {:ok, ".webp"}
      _other -> {:error, :not_an_image}
    end
  end

  defp random_name, do: Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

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
