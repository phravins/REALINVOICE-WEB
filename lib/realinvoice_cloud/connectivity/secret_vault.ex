defmodule RealinvoiceCloud.Connectivity.SecretVault do
  @moduledoc """
  Encrypts desk signing secrets at rest with AES-256-GCM.

  The key is `:sync_vault_key` (env `SYNC_VAULT_KEY`, at least 32 bytes) or,
  when that is unset, derived from the endpoint's `secret_key_base`. A stored
  value is `<<version, iv::12 bytes, tag::16 bytes, ciphertext>>`; GCM's tag
  means a tampered or wrongly keyed value fails to decrypt instead of yielding
  a wrong secret.
  """

  @version 1
  @aad "realinvoice.sync.signing-secret.v1"

  @doc "Encrypts a secret for storage."
  def encrypt(plaintext) when is_binary(plaintext) do
    iv = :crypto.strong_rand_bytes(12)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, plaintext, @aad, 16, true)

    <<@version, iv::binary-size(12), tag::binary-size(16), ciphertext::binary>>
  end

  @doc "Decrypts a stored secret, or returns `:error`."
  def decrypt(<<@version, iv::binary-size(12), tag::binary-size(16), ciphertext::binary>>) do
    case :crypto.crypto_one_time_aead(:aes_256_gcm, key(), iv, ciphertext, @aad, tag, false) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> :error
    end
  end

  def decrypt(_other), do: :error

  defp key do
    case Application.get_env(:realinvoice_cloud, :sync_vault_key) do
      key when is_binary(key) and byte_size(key) >= 32 ->
        :crypto.hash(:sha256, key)

      _ ->
        secret_key_base =
          Application.fetch_env!(:realinvoice_cloud, RealinvoiceCloudWeb.Endpoint)[
            :secret_key_base
          ]

        Plug.Crypto.KeyGenerator.generate(secret_key_base, "realinvoice sync vault", length: 32)
    end
  end
end
