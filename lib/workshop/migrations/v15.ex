defmodule Workshop.Migrations.V15 do
  @moduledoc """
  Version 15: docs in the chat (docs/workshop.md, "Docs in the chat"):

    * `workshop_docs.questions`: the questions a doc version answers (at
      most 20, each 1 to 140 characters), versioned with the doc: adding
      or removing one is a new version with a why.
    * `workshop_doc_mentions`: which messages and releases reference a doc
      (`#doc:<slug>`), written when the message or release is, so a doc's
      page lists where it is mentioned without reading message text.
    * `workshop_doc_events`: a doc's change recorded against a thread (a
      quiet line in its flow): the doc, the change, the why, the agent
      that made it, and how many changes one line stands for.

  Expand-only, the library's own tables alone: one column with a constant
  default on `workshop_docs` (a catalog change) and its check (a read of
  that table under its lock), and two new tables whose foreign keys name
  `workshop_threads`, `workshop_messages`, `workshop_releases` and
  `workshop_agents` only. Nothing names `users` or any host table.
  `down` drops the two tables and the column (`Workshop.Migration.down/1`
  refuses while they hold data, unless `drop_data: true`).
  """

  use Ecto.Migration

  @plain ~S"'[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'"

  def up do
    alter table(:workshop_docs) do
      add_if_not_exists :questions, {:array, :text},
        null: false,
        default: fragment("'{}'::text[]")
    end

    constraint!(:workshop_docs, :workshop_docs_questions,
      check: "cardinality(questions) <= 20 AND array_to_string(questions, '') !~ #{@plain}"
    )

    create_if_not_exists table(:workshop_doc_mentions, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :doc_slug, :text, null: false
      add :message_id, references(:workshop_messages, type: :bigint, on_delete: :delete_all)
      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :delete_all)
      add :release_id, references(:workshop_releases, type: :bigint, on_delete: :delete_all)
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_doc_mentions, :workshop_doc_mentions_source,
      check:
        "(message_id IS NOT NULL AND thread_id IS NOT NULL AND release_id IS NULL) OR " <>
          "(release_id IS NOT NULL AND message_id IS NULL AND thread_id IS NULL)"
    )

    create_if_not_exists index(:workshop_doc_mentions, [:doc_slug, :inserted_at],
                           name: :workshop_doc_mentions_by_doc
                         )

    create_if_not_exists index(:workshop_doc_mentions, [:release_id],
                           name: :workshop_doc_mentions_by_release
                         )

    create_if_not_exists table(:workshop_doc_events, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :delete_all),
        null: false

      add :doc_slug, :text, null: false
      add :change, :text, null: false
      add :why, :text, null: false
      add :actor_kind, :text, null: false
      add :actor_agent, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :changes, :integer, null: false, default: 1
      # The thread's newest message when the line was last touched: where
      # it stands in the flow, and whether a change may fold into it.
      add :after_message, :bigint, null: false, default: 0
      add :inserted_at, :utc_datetime_usec, null: false
      add :updated_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_doc_events, :workshop_doc_events_shape,
      check:
        "change IN ('created', 'updated', 'retagged', 'deleted') AND changes >= 1 " <>
          "AND char_length(why) BETWEEN 1 AND 500 AND actor_kind IN ('deployer', 'builder')"
    )

    create_if_not_exists index(:workshop_doc_events, [:thread_id, :after_message],
                           name: :workshop_doc_events_by_thread
                         )
  end

  def down do
    drop_if_exists table(:workshop_doc_events)
    drop_if_exists table(:workshop_doc_mentions)

    alter table(:workshop_docs) do
      remove_if_exists :questions, {:array, :text}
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
