defmodule Workshop.Migrations.V16 do
  @moduledoc """
  Version 16: questions in the chat (docs/workshop.md, "Questions in the
  chat"):

    * `workshop_forms`: an agent's form of questions, attached to the text
      message that carries it (`message_id`; the message's words are a
      plain-text copy for a client that does not know forms): its intro,
      its questions (`questions`, JSON), whether it is open, answered or
      withdrawn, and the answer: the person's message that carries it
      (`answer_message_id`) and the choices (`answers`, JSON).

  Expand-only, the library's own tables alone: one new table whose foreign
  keys name `workshop_threads` and `workshop_messages` only. Nothing names
  `users` or a host table. `down` drops the table
  (`Workshop.Migration.down/1` refuses while it holds rows, unless
  `drop_data: true`).
  """

  use Ecto.Migration

  @plain ~S"'[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'"

  def up do
    create_if_not_exists table(:workshop_forms, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :delete_all),
        null: false

      add :message_id, references(:workshop_messages, type: :bigint, on_delete: :delete_all),
        null: false

      add :intro, :text
      add :questions, :jsonb, null: false
      add :state, :text, null: false, default: "open"

      add :answer_message_id,
          references(:workshop_messages, type: :bigint, on_delete: :nilify_all)

      add :answers, :jsonb
      add :answered_at, :utc_datetime_usec
      add :withdrawn_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_forms, :workshop_forms_shape,
      check:
        "state IN ('open', 'answered', 'withdrawn') AND jsonb_typeof(questions) = 'array' " <>
          "AND jsonb_array_length(questions) BETWEEN 1 AND 10 " <>
          "AND (intro IS NULL OR (char_length(intro) BETWEEN 1 AND 280 AND intro !~ #{@plain})) " <>
          "AND ((state = 'answered') = (answers IS NOT NULL AND answered_at IS NOT NULL)) " <>
          "AND ((state = 'withdrawn') = (withdrawn_at IS NOT NULL))"
    )

    create_if_not_exists unique_index(:workshop_forms, [:message_id],
                           name: :workshop_forms_message
                         )

    create_if_not_exists index(:workshop_forms, [:thread_id, :state],
                           name: :workshop_forms_by_thread
                         )

    create_if_not_exists index(:workshop_forms, [:answer_message_id],
                           name: :workshop_forms_by_answer
                         )
  end

  def down do
    drop_if_exists table(:workshop_forms)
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
