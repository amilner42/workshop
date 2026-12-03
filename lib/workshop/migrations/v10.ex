defmodule Workshop.Migrations.V10 do
  @moduledoc """
  Version 10: the knowledge base (docs/workshop.md, "Truths"):

    * `workshop_truths`: one short statement about the host app (`line`,
      `use_when`, an optional `body`), born in a thread by an agent, never
      edited in place: replacing one ends it (`valid_until`, `state`
      `replaced`) and its successor names it (`replaces_id`, once). Who
      wrote it (`author_kind`, explicitly; `agent_id`; a builder's
      `author_person`), who asked (`asked_by`, `asked_message_id`), where
      (`thread_id`, `message_id`), who last confirmed it, its pin, who
      ended it, its read counters and a full-text `search` column
      (generated, stored).
    * `workshop_truth_tags`, `workshop_truth_links` (pointers between
      truths), `workshop_truth_cites` (an agent's message leaning on a
      truth), `workshop_truth_disputes` (a correction under way, one open a
      truth), `workshop_truth_events` and `workshop_truth_event_reads` (the
      bell's entries about truths, and each reader's mark in them).
    * `workshop_messages.truth_id` and `workshop_threads.truth_id`
      (nullable): a `truth` or `dispute` line names its truth; a correction
      thread names the truth it corrects. The author rule and the
      builder's kinds are relaxed (`truth` an agent's, `dispute` either's),
      and a new check keeps `truth_id` to those two kinds.

  Expand-only: new tables, two nullable columns, two checks relaxed and one
  new check validated as it is added (a scan of `workshop_messages` under
  its lock). Code from before v10 runs on it: it never writes the new kinds
  and never reads the new tables. `down` deletes the `truth` and `dispute`
  lines, puts both relaxed checks back as v9 had them (the author check as v7 left it, the builder check as v5 left it), and drops the rest.
  """

  use Ecto.Migration

  @author_v7 "(author_kind = 'user' AND kind IN ('text', 'answer', 'move')) OR " <>
               "(author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval', 'handover'))"

  @author_v10 "(author_kind = 'user' AND kind IN ('text', 'answer', 'move', 'dispute')) OR " <>
                "(author_kind = 'agent' AND user_id IS NULL AND " <>
                "kind IN ('text', 'status', 'approval', 'handover', 'truth', 'dispute'))"

  @agent_v5 "agent_id IS NULL OR (author_kind = 'agent' AND kind IN ('text', 'status', 'handover'))"

  @agent_v10 "agent_id IS NULL OR " <>
               "(author_kind = 'agent' AND kind IN ('text', 'status', 'handover', 'truth', 'dispute'))"

  @search "setweight(to_tsvector('english'::regconfig, line), 'A') || " <>
            "setweight(to_tsvector('english'::regconfig, use_when), 'B') || " <>
            "setweight(to_tsvector('english'::regconfig, coalesce(body, '')), 'C')"

  def up do
    create_if_not_exists table(:workshop_truths, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :line, :text, null: false
      add :use_when, :text, null: false
      add :body, :text
      add :state, :text, null: false
      add :valid_from, :utc_datetime_usec, null: false
      add :valid_until, :utc_datetime_usec
      add :replaces_id, references(:workshop_truths, type: :bigint, on_delete: :nothing)
      add :retired_reason, :text

      add :thread_id,
          references(:workshop_threads, type: :bigint, on_delete: :nilify_all)

      add :message_id,
          references(:workshop_messages, type: :bigint, on_delete: :nilify_all)

      # Who wrote it, kept as it was: the kind explicitly, and a builder's
      # person, so the agent row going never makes it the deployer's.
      add :author_kind, :text, null: false
      add :agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :author_person, references(:users, type: :uuid, on_delete: :nilify_all)
      add :asked_by, references(:users, type: :uuid, on_delete: :nilify_all)

      add :asked_message_id,
          references(:workshop_messages, type: :bigint, on_delete: :nilify_all)

      add :confirmed_at, :utc_datetime_usec
      add :confirmed_by, references(:users, type: :uuid, on_delete: :nilify_all)
      # The newest confirmation's role (any); the newest owner's is a review.
      add :confirmed_role, :text
      add :reviewed_at, :utc_datetime_usec
      add :reviewed_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :pinned_at, :utc_datetime_usec
      add :pinned_by, references(:users, type: :uuid, on_delete: :nilify_all)
      # Who ended it (replaced or retired): a person, or an agent (a
      # builder's id; neither: the deployer).
      add :ended_by_kind, :text
      add :ended_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :ended_agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :boots, :bigint, null: false, default: 0
      add :finds, :bigint, null: false, default: 0
      add :gets, :bigint, null: false, default: 0
      add :cites, :bigint, null: false, default: 0
      add :builder_cites, :bigint, null: false, default: 0
      add :last_used_at, :utc_datetime_usec
      add :erased_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
      add :search, :tsvector, generated: "ALWAYS AS (#{@search}) STORED"
    end

    constraint!(:workshop_truths, :workshop_truths_state,
      check: "state IN ('active', 'disputed', 'retired', 'replaced')"
    )

    constraint!(:workshop_truths, :workshop_truths_line,
      check: "char_length(line) BETWEEN 1 AND 200 AND strpos(line, E'\\n') = 0"
    )

    constraint!(:workshop_truths, :workshop_truths_use_when,
      check: "char_length(use_when) BETWEEN 1 AND 120 AND strpos(use_when, E'\\n') = 0"
    )

    constraint!(:workshop_truths, :workshop_truths_body,
      check: "body IS NULL OR (char_length(body) <= 1200 AND octet_length(body) <= 4800)"
    )

    constraint!(:workshop_truths, :workshop_truths_valid_until,
      check: "(valid_until IS NULL) = (state IN ('active', 'disputed'))"
    )

    constraint!(:workshop_truths, :workshop_truths_retired_reason,
      check:
        "(retired_reason IS NOT NULL) = (state = 'retired') AND " <>
          "(retired_reason IS NULL OR char_length(retired_reason) BETWEEN 1 AND 200)"
    )

    constraint!(:workshop_truths, :workshop_truths_author_kind,
      check:
        "author_kind IN ('deployer', 'builder', 'seed') AND (agent_id IS NULL OR author_kind = 'builder')"
    )

    constraint!(:workshop_truths, :workshop_truths_ended_by_kind,
      check: "ended_by_kind IS NULL OR ended_by_kind IN ('user', 'agent')"
    )

    constraint!(:workshop_truths, :workshop_truths_confirmed_role,
      check: "confirmed_role IS NULL OR confirmed_role IN ('owner', 'member')"
    )

    create_if_not_exists unique_index(:workshop_truths, [:replaces_id],
                           where: "replaces_id IS NOT NULL",
                           name: :workshop_truths_replaced_once
                         )

    create_if_not_exists index(:workshop_truths, [:search],
                           using: "GIN",
                           name: :workshop_truths_search_index
                         )

    create_if_not_exists index(:workshop_truths, [:state])

    create_if_not_exists index(:workshop_truths, [:pinned_at],
                           where: "pinned_at IS NOT NULL",
                           name: :workshop_truths_pinned_index
                         )

    create_if_not_exists index(:workshop_truths, [:thread_id])

    create_if_not_exists table(:workshop_truth_tags, primary_key: false) do
      add :truth_id, references(:workshop_truths, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :tag, :text, primary_key: true
    end

    constraint!(:workshop_truth_tags, :workshop_truth_tags_tag,
      check: "tag ~ '^[a-z0-9][a-z0-9:-]{0,31}$'"
    )

    create_if_not_exists index(:workshop_truth_tags, [:tag])

    create_if_not_exists table(:workshop_truth_links, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :from_id, references(:workshop_truths, type: :bigint, on_delete: :nothing), null: false

      add :to_id, references(:workshop_truths, type: :bigint, on_delete: :nothing), null: false
      add :note, :text, null: false
      add :by_kind, :text, null: false
      add :agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :by_person, references(:users, type: :uuid, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_truth_links, :workshop_truth_links_note,
      check: "char_length(note) BETWEEN 1 AND 120 AND strpos(note, E'\\n') = 0"
    )

    constraint!(:workshop_truth_links, :workshop_truth_links_not_self, check: "from_id <> to_id")

    constraint!(:workshop_truth_links, :workshop_truth_links_by_kind,
      check: "by_kind IN ('deployer', 'builder')"
    )

    create_if_not_exists unique_index(:workshop_truth_links, [:from_id, :to_id])
    create_if_not_exists index(:workshop_truth_links, [:to_id])

    create_if_not_exists table(:workshop_truth_disputes, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :truth_id, references(:workshop_truths, type: :bigint, on_delete: :nothing), null: false

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :nilify_all)
      add :opened_kind, :text, null: false
      add :opened_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :opened_agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :opened_person, references(:users, type: :uuid, on_delete: :nilify_all)
      add :reason, :text
      add :state, :text, null: false
      add :outcome, :text
      add :resolved_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :resolved_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_truth_disputes, :workshop_truth_disputes_state,
      check:
        "state IN ('flagged', 'dismissed', 'promoted', 'open', 'resolved') AND " <>
          "(outcome IS NULL OR outcome IN ('kept', 'withdrawn', 'replaced', 'retired')) AND " <>
          "(state = 'resolved') = (outcome IS NOT NULL) AND " <>
          "opened_kind IN ('user', 'deployer', 'builder') AND " <>
          "(state IN ('flagged', 'dismissed', 'promoted')) = (opened_kind = 'builder') AND " <>
          "(reason IS NULL OR char_length(reason) <= 2000) AND " <>
          "(opened_kind <> 'builder' OR reason IS NULL OR char_length(reason) <= 300)"
    )

    # A builder flags a truth once at a time.
    create_if_not_exists unique_index(:workshop_truth_disputes, [:truth_id, :opened_agent_id],
                           where: "state = 'flagged'",
                           name: :workshop_truth_disputes_one_flag
                         )

    create_if_not_exists unique_index(:workshop_truth_disputes, [:truth_id],
                           where: "state = 'open'",
                           name: :workshop_truth_disputes_one_open
                         )

    create_if_not_exists index(:workshop_truth_disputes, [:opened_by, :inserted_at])

    create_if_not_exists table(:workshop_truth_events, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :kind, :text, null: false

      add :truth_id, references(:workshop_truths, type: :bigint, on_delete: :nothing), null: false

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :nilify_all)
      add :actor_id, references(:users, type: :uuid, on_delete: :nilify_all)
      # Who did it, as it was: a person, the deployer or a builder (and
      # that builder's person, so its name renders if the agent goes).
      add :actor_kind, :text
      add :actor_agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :actor_person, references(:users, type: :uuid, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_truth_events, :workshop_truth_events_kind,
      check: "kind IN ('disputed', 'flagged', 'resolved', 'pin_dropped')"
    )

    constraint!(:workshop_truth_events, :workshop_truth_events_actor_kind,
      check: "actor_kind IS NULL OR actor_kind IN ('user', 'deployer', 'builder')"
    )

    create_if_not_exists table(:workshop_truth_event_reads, primary_key: false) do
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true
      add :last_event_id, :bigint, null: false
    end

    create_if_not_exists table(:workshop_truth_cites, primary_key: false) do
      add :message_id, references(:workshop_messages, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :truth_id, references(:workshop_truths, type: :bigint, on_delete: :nothing),
        primary_key: true

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :delete_all),
        null: false

      add :by_kind, :text, null: false
      add :agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_truth_cites, :workshop_truth_cites_by_kind,
      check: "by_kind IN ('deployer', 'builder')"
    )

    create_if_not_exists index(:workshop_truth_cites, [:truth_id, :inserted_at])
    create_if_not_exists index(:workshop_truth_cites, [:thread_id])

    alter table(:workshop_messages) do
      add_if_not_exists :truth_id,
                        references(:workshop_truths, type: :bigint, on_delete: :nothing)
    end

    alter table(:workshop_threads) do
      add_if_not_exists :truth_id,
                        references(:workshop_truths, type: :bigint, on_delete: :nothing)
    end

    # v7's author rule, with `truth` among an agent's kinds and `dispute`
    # among both (a relaxation).
    relax!(:workshop_messages_author, "dispute", @author_v10)

    # v5's builder rule, with the two new kinds a builder may write.
    relax!(:workshop_messages_agent, "truth", @agent_v10)

    constraint!(:workshop_messages, :workshop_messages_truth,
      check: "(kind IN ('truth', 'dispute')) = (truth_id IS NOT NULL)"
    )
  end

  def down do
    execute("ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_truth")
    execute("DELETE FROM workshop_messages WHERE kind IN ('truth', 'dispute')")

    execute(
      "ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author, " <>
        "ADD CONSTRAINT workshop_messages_author CHECK (#{@author_v7})"
    )

    execute(
      "ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_agent, " <>
        "ADD CONSTRAINT workshop_messages_agent CHECK (#{@agent_v5})"
    )

    alter table(:workshop_threads) do
      remove_if_exists :truth_id, :bigint
    end

    alter table(:workshop_messages) do
      remove_if_exists :truth_id, :bigint
    end

    drop_if_exists table(:workshop_truth_cites)
    drop_if_exists table(:workshop_truth_event_reads)
    drop_if_exists table(:workshop_truth_events)
    drop_if_exists table(:workshop_truth_disputes)
    drop_if_exists table(:workshop_truth_links)
    drop_if_exists table(:workshop_truth_tags)
    drop_if_exists table(:workshop_truths)
  end

  # A check replaced by its relaxed form, only while it is not already
  # (its definition does not yet name `marker`).
  defp relax!(name, marker, check) do
    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = '#{name}'
                       AND conrelid = to_regclass('workshop_messages')
                       AND pg_get_constraintdef(oid) LIKE '%#{marker}%') THEN
        ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS #{name},
          ADD CONSTRAINT #{name} CHECK (#{check});
      END IF;
    END $$
    """)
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
