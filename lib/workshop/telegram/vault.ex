defmodule Workshop.Telegram.Vault do
  @moduledoc """
  An owner's bot token at rest (docs/workshop.md, "Telegram"): sealed with
  AES-256-GCM (authenticated: a box altered, or opened with another key
  or for another account, does not open) under a key derived from the
  host's secret (`Workshop.Config.encryption_secret/0`) with PBKDF2
  (`Plug.Crypto.KeyGenerator`) and a salt of the library's own, bound to
  the account it belongs to (the account id is the associated data).

  A box is `<<1, iv::12 bytes, tag::16 bytes, ciphertext>>`. Without a
  secret configured nothing is sealed or opened (`{:error, :no_key}`,
  `:error`): Telegram is off. A box that does not open is `:error`, never
  a raise: the owner is told to connect the bot again.
  """

  alias Workshop.Telegram.Secret

  @version 1
  @salt "workshop telegram bot token v1"

  @doc "Whether a key can be had (a secret is configured)."
  def ready?, do: key() != nil

  @doc "Seal a token for `user_id`: `{:ok, box}` or `{:error, :no_key}`."
  def seal(user_id, %Secret{value: token}) when is_binary(user_id) do
    case key() do
      nil ->
        {:error, :no_key}

      key ->
        iv = :crypto.strong_rand_bytes(12)

        {ciphertext, tag} =
          :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, token, aad(user_id), 16, true)

        {:ok, <<@version, iv::binary-size(12), tag::binary-size(16), ciphertext::binary>>}
    end
  end

  @doc "Open `user_id`'s box: `{:ok, %Secret{}}`, or `:error` (no key, another key, another account, altered)."
  def open(user_id, <<@version, iv::binary-size(12), tag::binary-size(16), ciphertext::binary>>)
      when is_binary(user_id) do
    with key when is_binary(key) <- key(),
         token when is_binary(token) <-
           :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             key,
             iv,
             ciphertext,
             aad(user_id),
             tag,
             false
           ) do
      {:ok, Secret.new(token)}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def open(_user_id, _box), do: :error

  defp aad(user_id), do: "workshop-telegram:" <> String.downcase(user_id)

  @doc """
  A pairing code's digest: HMAC-SHA256 under a key derived from the same
  host secret with a label of its own (never the sealing key). Without a
  secret configured, a digest of nothing useful: Telegram is off then and
  no code is made.
  """
  def code_mac(code) when is_binary(code) do
    key = derived("workshop telegram pairing code v1") || :crypto.strong_rand_bytes(32)
    :crypto.mac(:hmac, :sha256, key, code)
  end

  defp key, do: derived(@salt)

  # Derived once per secret and label (PBKDF2 is slow on purpose), kept by
  # the secret's digest, never by the secret itself.
  defp derived(salt) do
    case Workshop.Config.encryption_secret() do
      nil ->
        nil

      secret ->
        slot = {__MODULE__, salt, :crypto.hash(:sha256, secret)}

        case :persistent_term.get(slot, nil) do
          nil ->
            key =
              Plug.Crypto.KeyGenerator.generate(secret, salt,
                iterations: 10_000,
                length: 32,
                digest: :sha256
              )

            :persistent_term.put(slot, key)
            key

          key ->
            key
        end
    end
  end
end
