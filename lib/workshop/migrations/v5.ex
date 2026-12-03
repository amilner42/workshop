defmodule Workshop.Migrations.V5 do
  @moduledoc """
  Version 5: several agents (docs/workshop.md, "Agents"):

    * `workshop_agents`: an agent minted for one person (`user_id`), its
      `kind` (`builder`: the one kind that is minted; the deployer is the
      host's configured token and has no row), the sha256 of its token
      (`token_hash`, unique; the token itself is never stored),
      `inserted_at` and `revoked_at`. One unrevoked agent a person (a
      unique partial index). It has no name of its own: it is shown as
      "<its person's username now>'s agent", derived at read time.
      Deleting the account keeps the row (its `user_id` null: the agent no
      longer works for anyone, so it is not active).
    * `workshop_threads.agent_id`: the agent that owns the thread; null is
      the deployer. `workshop_threads.status_agent_id`: the builder that set
      the thread's status line (null: the deployer, or no status). A thread whose agent is revoked, or whose person no
      longer holds a role, is the deployer's again (read so, never
      rewritten).
    * `workshop_messages.agent_id`: the agent that wrote an agent's message;
      null is the deployer (every agent message before v5 is the
      deployer's). `workshop_messages.handover_ref`: a handover's ref.
    * `kind = 'handover'`: a builder hands a thread's work to the deployer.
      v1's author check is replaced by the same rule with `handover` among
      an agent's kinds (a relaxation); two new checks keep `agent_id` to an
      agent's texts, status lines and handovers (never a card: only the
      deployer posts one), and a handover to an agent's row with a ref.

  Expand-only: a new table, four nullable columns, indexes, and a check
  relaxed. Nothing is rewritten. The two new checks are validated as they
  are added: one scan of `workshop_messages` under its lock, which at a
  Workshop's size is a moment. Code still running v4's library on this
  schema reads every thread as the deployer's and every agent message as
  "Agent": it would hand the deployer a builder's thread's lines for the
  length of a rolling deploy, so mint no agent until the deploy is done.

  `down` drops the checks, the handovers, the columns and the table, and
  puts v1's author check back.
  """

  use Ecto.Migration

  @author_v1 "(author_kind = 'user' AND kind IN ('text', 'answer')) OR " <>
               "(author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval'))"

  @author_v5 "(author_kind = 'user' AND kind IN ('text', 'answer')) OR " <>
               "(author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval', 'handover'))"

  def up do
    create_if_not_exists table(:workshop_agents, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :kind, :text, null: false
      add :user_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :token_hash, :binary, null: false
      add :inserted_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
    end

    constraint!(:workshop_agents, :workshop_agents_kind, check: "kind IN ('builder')")

    constraint!(:workshop_agents, :workshop_agents_token_hash,
      check: "octet_length(token_hash) = 32"
    )

    create_if_not_exists unique_index(:workshop_agents, [:token_hash],
                           name: :workshop_agents_one_a_token
                         )

    create_if_not_exists unique_index(:workshop_agents, [:user_id],
                           where: "revoked_at IS NULL AND user_id IS NOT NULL",
                           name: :workshop_agents_one_a_person
                         )

    alter table(:workshop_threads) do
      add_if_not_exists :agent_id,
                        references(:workshop_agents, type: :bigint, on_delete: :nilify_all)

      add_if_not_exists :status_agent_id,
                        references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
    end

    create_if_not_exists index(:workshop_threads, [:agent_id])

    alter table(:workshop_messages) do
      add_if_not_exists :agent_id,
                        references(:workshop_agents, type: :bigint, on_delete: :nilify_all)

      add_if_not_exists :handover_ref, :text
    end

    # v1's author rule, with a handover among an agent's kinds.
    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_author'
                       AND conrelid = to_regclass('workshop_messages')
                       AND pg_get_constraintdef(oid) LIKE '%handover%') THEN
        ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author,
          ADD CONSTRAINT workshop_messages_author CHECK (#{@author_v5});
      END IF;
    END $$
    """)

    constraint!(:workshop_messages, :workshop_messages_agent,
      check:
        "agent_id IS NULL OR (author_kind = 'agent' AND kind IN ('text', 'status', 'handover'))"
    )

    constraint!(:workshop_messages, :workshop_messages_handover,
      check:
        "(kind = 'handover') = (handover_ref IS NOT NULL) AND " <>
          "(kind <> 'handover' OR agent_id IS NOT NULL)"
    )
  end

  def down do
    execute("ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_handover")
    execute("ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_agent")
    execute("DELETE FROM workshop_messages WHERE kind = 'handover'")

    execute(
      "ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author, " <>
        "ADD CONSTRAINT workshop_messages_author CHECK (#{@author_v1})"
    )

    alter table(:workshop_messages) do
      remove_if_exists :handover_ref, :text
      remove_if_exists :agent_id, :bigint
    end

    alter table(:workshop_threads) do
      remove_if_exists :status_agent_id, :bigint
      remove_if_exists :agent_id, :bigint
    end

    drop_if_exists table(:workshop_agents)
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
