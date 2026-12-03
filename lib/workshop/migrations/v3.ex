defmodule Workshop.Migrations.V3 do
  @moduledoc """
  Version 3: people talking to people (docs/workshop.md, "Asides",
  "Reactions"):

    * `workshop_messages.aside` (boolean, not null, default false): a
      person's message that tags someone. The agent never reads one. A check
      keeps it to people's texts.
    * `workshop_tags`: who a message tags, by account (`message_id`,
      `user_id`, and the words as written, `@name`), one row per person per
      message. Goes with its message and with the account.
    * `workshop_reactions`: one reaction of a kind per person per message
      (`message_id`, `user_id`, `reaction`, the primary key, and
      `inserted_at`). Goes with its message and with the account. Which
      kinds exist is `Workshop.Rules.reactions/0`'s, not the table's.

  Expand-only: a column with a constant default (no row is rewritten) and
  two new tables. Code running v2's library on this schema (during a
  rolling deploy) reads and writes as it did; it simply knows nothing of
  asides, so a host should not let people write them before the new code
  is everywhere (one machine, or a deploy that finishes).

  `down` drops the two tables and the column.
  """

  use Ecto.Migration

  def up do
    alter table(:workshop_messages) do
      add_if_not_exists :aside, :boolean, null: false, default: false
    end

    constraint!(:workshop_messages, :workshop_messages_aside,
      check: "NOT aside OR (author_kind = 'user' AND kind = 'text')"
    )

    create_if_not_exists table(:workshop_tags, primary_key: false) do
      add :message_id,
          references(:workshop_messages, type: :bigint, on_delete: :delete_all),
          primary_key: true

      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true
      add :written, :text, null: false
    end

    # A person's notes, for their bell.
    create_if_not_exists index(:workshop_tags, [:user_id, :message_id])

    create_if_not_exists table(:workshop_reactions, primary_key: false) do
      add :message_id,
          references(:workshop_messages, type: :bigint, on_delete: :delete_all),
          primary_key: true

      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true
      add :reaction, :text, null: false, primary_key: true
      add :inserted_at, :utc_datetime_usec, null: false
    end
  end

  def down do
    drop_if_exists table(:workshop_reactions)
    drop_if_exists table(:workshop_tags)
    execute("ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_aside")

    alter table(:workshop_messages) do
      remove_if_exists :aside, :boolean
    end
  end

  # A check, added only when no constraint of that name exists.
  defp constraint!(table, name, check: check) do
    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = '#{name}'
                       AND conrelid = to_regclass('#{table}')) THEN
        ALTER TABLE #{table} ADD CONSTRAINT #{name} CHECK (#{check});
      END IF;
    END $$
    """)
  end
end
