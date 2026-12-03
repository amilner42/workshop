defmodule Workshop.Migrations.V9 do
  @moduledoc """
  Version 9: an owner's Telegram (docs/workshop.md, "Telegram"):

    * `workshop_telegram`: one row an owner (`user_id`, the key): their
      own bot's token, sealed (`token_box`: AES-256-GCM under a key the
      host's secret derives, bound to the account; never the token in
      clear), the bot's username, the private chat it was paired with
      (`chat_id`, null until paired), the pairing code's keyed digest and when it
      expires (null when none is waiting), whether delivery is on
      (`enabled`), whether an excerpt rides along (`excerpt`), why
      delivery stopped by itself (`problem`: Telegram refused the token or
      the chat), and `updated_at`. Goes with the account.

  Expand-only: one new table. `down` drops it.
  """

  use Ecto.Migration

  def up do
    create_if_not_exists table(:workshop_telegram, primary_key: false) do
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true
      add :token_box, :binary, null: false
      add :bot_username, :text, null: false
      add :chat_id, :bigint
      add :code_hash, :binary
      add :code_expires_at, :utc_datetime_usec
      add :enabled, :boolean, null: false, default: true
      add :excerpt, :boolean, null: false, default: false
      add :problem, :text
      add :updated_at, :utc_datetime_usec, null: false
    end
  end

  def down do
    drop_if_exists table(:workshop_telegram)
  end
end
