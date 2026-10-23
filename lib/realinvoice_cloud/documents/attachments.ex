defmodule RealinvoiceCloud.Documents.Attachments do
  @moduledoc """
  Private storage for purchase-bill attachments.

    * Files are written **outside the web root** (`:private_uploads_dir`), under
      a random 256-bit name with no extension, so nothing can be fetched by
      guessing a URL and no file is ever executed or served by `Plug.Static`.
    * The type is decided by the file's **first bytes** (PDF, PNG, JPEG, WebP),
      and must agree with its extension; anything else is refused.
    * At most #{div(10_000_000, 1_000_000)} MB per file.
    * The only way out is `RealinvoiceCloudWeb.Documents.AttachmentController`,
      which checks the user's role and sends the file as a download.
  """

  import Ecto.Query, warn: false

  alias RealinvoiceCloud.Documents.Attachment
  alias RealinvoiceCloud.Repo

  @max_bytes 10_000_000

  @types %{
    "application/pdf" => ~w(.pdf),
    "image/png" => ~w(.png),
    "image/jpeg" => ~w(.jpg .jpeg),
    "image/webp" => ~w(.webp)
  }

  def max_bytes, do: @max_bytes
  def accept, do: @types |> Map.values() |> List.flatten()

  @doc "The directory attachment bytes are kept in."
  def storage_dir do
    Application.get_env(:realinvoice_cloud, :private_uploads_dir) ||
      Application.app_dir(:realinvoice_cloud, "priv/private_uploads")
  end

  @doc """
  Stores an uploaded file for a purchase bill. `upload` is a map with `:path`
  (the temporary file) and `:client_name`. Returns `{:ok, attachment}` or
  `{:error, reason}` where reason is a sentence for the user.
  """
  def store(bill_id, %{path: path, client_name: client_name}, uploaded_by) do
    with {:ok, %{size: size}} <- File.stat(path),
         :ok <- check_size(size),
         {:ok, head} <- read_head(path),
         {:ok, content_type} <- sniff(head),
         :ok <- check_extension(content_type, client_name) do
      key = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      dest = file_path(key)
      File.mkdir_p!(Path.dirname(dest))
      File.cp!(path, dest)
      File.chmod(dest, 0o600)

      %Attachment{}
      |> Ecto.Changeset.change(
        purchase_bill_id: bill_id,
        filename: safe_name(client_name),
        content_type: content_type,
        byte_size: size,
        sha256: path |> File.stream!(65_536) |> hash(),
        storage_key: key,
        uploaded_by: uploaded_by
      )
      |> Repo.insert()
      |> case do
        {:ok, attachment} ->
          {:ok, attachment}

        error ->
          File.rm(dest)
          error
      end
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, _posix} -> {:error, "the file could not be read"}
    end
  end

  @doc "The full path of an attachment's bytes."
  def file_path(%Attachment{storage_key: key}), do: file_path(key)

  def file_path(key) when is_binary(key) do
    unless Regex.match?(~r/^[A-Za-z0-9_-]{40,}$/, key),
      do: raise(ArgumentError, "bad storage key")

    Path.join([storage_dir(), String.slice(key, 0, 2), key])
  end

  def get!(id), do: Repo.get!(Attachment, id)

  @doc "Removes an attachment row and its bytes."
  def delete(%Attachment{} = attachment) do
    with {:ok, deleted} <- Repo.delete(attachment) do
      _ = File.rm(file_path(deleted))
      {:ok, deleted}
    end
  end

  defp check_size(size) when size <= 0, do: {:error, "the file is empty"}
  defp check_size(size) when size > @max_bytes, do: {:error, "the file is larger than 10 MB"}
  defp check_size(_size), do: :ok

  defp read_head(path) do
    File.open(path, [:read, :binary], fn file -> IO.binread(file, 16) end)
  end

  defp sniff(<<"%PDF-", _::binary>>), do: {:ok, "application/pdf"}
  defp sniff(<<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>), do: {:ok, "image/png"}
  defp sniff(<<0xFF, 0xD8, 0xFF, _::binary>>), do: {:ok, "image/jpeg"}
  defp sniff(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: {:ok, "image/webp"}
  defp sniff(_other), do: {:error, "only PDF, PNG, JPEG or WebP files can be attached"}

  defp check_extension(content_type, name) do
    ext = name |> Path.extname() |> String.downcase()

    if ext in Map.fetch!(@types, content_type),
      do: :ok,
      else: {:error, "the file's contents do not match its #{ext} extension"}
  end

  # Kept only for display and the download's filename: path parts and anything
  # outside a plain set of characters are dropped.
  defp safe_name(name) do
    name
    |> Path.basename()
    |> String.replace(~r/[^A-Za-z0-9._ -]/, "_")
    |> String.slice(0, 120)
    |> case do
      "" -> "attachment"
      safe -> safe
    end
  end

  defp hash(stream) do
    stream
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end
end
