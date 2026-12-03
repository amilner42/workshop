defmodule Workshop.Migrations.V7 do
  @moduledoc """
  Version 7: my agent (docs/workshop.md, "My agent"):

    * `workshop_presence`: when each agent's loop last checked in (`key`:
      `deployer` or `builder:<id>`, `seen_at`), written at most every
      twenty seconds a node per agent; an agent seen within the online
      window (sixty seconds by default) is online.
    * `workshop_agent_prefs`: a person's choice for the threads they start
      (`route`: `auto`, `mine` or `main`, a check); goes with the account.
    * `workshop_agent_requests`: a member's request for an agent (`user_id`,
      `state` pending|approved|declined|revealed|void, who decided and
      when, the agent it became). One pending a person (a unique partial
      index). No token is ever stored here: an approved request is minted
      only when its member reveals it.
    * `workshop_agent_events` and `workshop_agent_event_reads`: every add,
      request, approval, decline, cancelled approval and removal of an agent (`kind`, `actor_id`,
      `subject_id`, `agent_id`), for the owners' bells, and each reader's
      mark in them.
    * `workshop_messages.routed` and `routed_agent_id`: whose inbox a
      person's message was for when it was written (the thread's owner
      then; null the deployer), so a line written before a thread moves
      stays with whoever had it. Rows before v6 are `routed = false` and
      read by the thread's owner now, as before.
    * `kind = 'move'` and `workshop_messages.move_agent_id`: a person moved
      the thread (to that builder; null the main agent). v1's author rule,
      as v5 left it (v6 did not touch it), is replaced by the same rule with `move` among a
      person's kinds (a relaxation); a check keeps `move_agent_id` to a
      move.

  Expand-only: new tables, nullable columns and a column with a constant
  default (no row rewritten), a check relaxed, and one new check validated
  as it is added (a scan of `workshop_messages` under its lock). `down`
  drops them, the moves with them, and puts the author rule back as v5 left it (v6 kept it).
  """

  use Ecto.Migration

  @author_v6 "(author_kind = 'user' AND kind IN ('text', 'answer')) OR " <>
               "(author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval', 'handover'))"

  @author_v7 "(author_kind = 'user' AND kind IN ('text', 'answer', 'move')) OR " <>
               "(author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval', 'handover'))"

  def up do
    create_if_not_exists table(:workshop_presence, primary_key: false) do
      add :key, :text, primary_key: true
      add :seen_at, :utc_datetime_usec, null: false
    end

    create_if_not_exists table(:workshop_agent_prefs, primary_key: false) do
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true
      add :route, :text, null: false
      add :updated_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_agent_prefs, :workshop_agent_prefs_route,
      check: "route IN ('auto', 'mine', 'main')"
    )

    create_if_not_exists table(:workshop_agent_requests, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), null: false
      add :state, :text, null: false
      add :decided_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :decided_at, :utc_datetime_usec
      add :agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_agent_requests, :workshop_agent_requests_state,
      check: "state IN ('pending', 'approved', 'declined', 'revealed', 'void')"
    )

    # One open request a person: waiting, or approved and not yet revealed.
    create_if_not_exists unique_index(:workshop_agent_requests, [:user_id],
                           where: "state IN ('pending', 'approved')",
                           name: :workshop_agent_requests_one_open
                         )

    create_if_not_exists table(:workshop_agent_events, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :kind, :text, null: false
      add :actor_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :subject_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :agent_id, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_agent_events, :workshop_agent_events_kind,
      check: "kind IN ('added', 'requested', 'approved', 'declined', 'removed', 'cancelled')"
    )

    create_if_not_exists index(:workshop_agent_events, [:actor_id, :inserted_at])

    create_if_not_exists table(:workshop_agent_event_reads, primary_key: false) do
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true
      add :last_event_id, :bigint, null: false
    end

    alter table(:workshop_messages) do
      add_if_not_exists :routed, :boolean, null: false, default: false
      add_if_not_exists :routed_agent_id, :bigint
      add_if_not_exists :move_agent_id, :bigint
    end

    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_author'
                       AND conrelid = to_regclass('workshop_messages')
                       AND pg_get_constraintdef(oid) LIKE '%move%') THEN
        ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author,
          ADD CONSTRAINT workshop_messages_author CHECK (#{@author_v7});
      END IF;
    END $$
    """)

    constraint!(:workshop_messages, :workshop_messages_move,
      check: "move_agent_id IS NULL OR kind = 'move'"
    )
  end

  def down do
    execute("ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_move")
    execute("DELETE FROM workshop_messages WHERE kind = 'move'")

    execute(
      "ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author, " <>
        "ADD CONSTRAINT workshop_messages_author CHECK (#{@author_v6})"
    )

    alter table(:workshop_messages) do
      remove_if_exists :move_agent_id, :bigint
      remove_if_exists :routed_agent_id, :bigint
      remove_if_exists :routed, :boolean
    end

    drop_if_exists table(:workshop_agent_event_reads)
    drop_if_exists table(:workshop_agent_events)
    drop_if_exists table(:workshop_agent_requests)
    drop_if_exists table(:workshop_agent_prefs)
    drop_if_exists table(:workshop_presence)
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
