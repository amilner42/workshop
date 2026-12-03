defmodule Workshop.Migrations.V1 do
  @moduledoc """
  Version 1 of the Workshop's tables (docs/workshop.md, "The rows"):

    * `users.workshop_role`: `owner`, `member` or null (a check), and one
      owner at most (a unique partial index; left out when the same run
      goes on to v2, which drops it). The host's `users` table (uuid `id`,
      `name`) must exist first. The catalog is read before any statement
      on `users`, and only what is missing is added (docs/host.md, "What
      the migrations touch outside workshop_*").

    * `workshop_threads`: a title, who made it (null for the agent), when it
      was archived, when it last spoke, and the agent's status line
      (`status_state`, `status_text`, `status_at`).
    * `workshop_messages`: the id is the cursor. `author_kind` is `user`
      (with `user_id` and the role it wrote in, `author_role`) or `agent`
      (no `user_id`). `kind` is `text`, `status`, `approval` (a card: title,
      ref, state) or `answer` (the owner's answer to a card, `answer_of`).
      A card's answer (`answered_by`, `answered_at`, `answered_role`),
      `spent_at` and `withdrawn_at` are each written once.
    * `workshop_files`: an image's bytes, its sniffed type and dimensions.
    * `workshop_reads`: the newest message id a reader has read in a thread.
    * `workshop_releases`: one row per deploy, an upsert by `version`.

  Account ids (`created_by`, `user_id`, `answered_by`, the reads'
  `user_id`) reference `users`: a deleted account's messages stay (their
  author null), its read marks go.

  Every piece is made only where it is missing, so a database that already
  holds this shape (made by an app's own migrations) is left as it is.
  Every type, default, index and check is spelled out, so the host's
  `migration_primary_key` and `migration_foreign_key` settings change
  nothing here.
  """

  use Ecto.Migration

  @role_check "workshop_role IS NULL OR workshop_role IN ('owner', 'member')"

  def up do
    role_column()
    tables()
    owner_index()
  end

  @doc """
  The Workshop's own v1 tables (no statement on `users` but their foreign
  keys to it, SHARE ROW EXCLUSIVE). `Workshop.Migration.up/1` runs
  `role_column/0` (ACCESS EXCLUSIVE on `users`, when anything is missing)
  before these and `owner_index/0` (SHARE) after, so a call never asks
  for a stronger lock on `users` than one it already holds.
  """
  def tables do
    create_if_not_exists table(:workshop_threads, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :title, :text, null: false
      add :created_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :archived_at, :utc_datetime_usec
      add :last_message_at, :utc_datetime_usec, null: false
      add :status_state, :text
      add :status_text, :text
      add :status_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create_if_not_exists index(:workshop_threads, [:last_message_at])

    create_if_not_exists table(:workshop_messages, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :delete_all),
        null: false

      add :author_kind, :text, null: false
      add :user_id, references(:users, type: :uuid, on_delete: :nilify_all)
      add :author_role, :text
      add :kind, :text, null: false
      add :body, :text, null: false, default: ""
      add :replies, {:array, :text}, null: false, default: []
      add :approval_title, :text
      add :approval_ref, :text
      add :approval_state, :text
      add :answered_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :answered_at, :utc_datetime_usec
      add :answered_role, :text

      add :answer_of, references(:workshop_messages, type: :bigint, on_delete: :nilify_all)

      add :inserted_at, :utc_datetime_usec, null: false
      add :spent_at, :utc_datetime_usec
      add :withdrawn_at, :utc_datetime_usec
    end

    # A database made before these two columns gets them here.
    alter table(:workshop_messages) do
      add_if_not_exists :spent_at, :utc_datetime_usec
      add_if_not_exists :withdrawn_at, :utc_datetime_usec
    end

    create_if_not_exists index(:workshop_messages, [:thread_id, :id])

    # The cards still waiting for the owner: pinned in the owner's list and
    # bell whether or not their thread is archived.
    create_if_not_exists index(:workshop_messages, [:thread_id],
                           where: "approval_state = 'pending'",
                           name: :workshop_messages_pending_cards
                         )

    # A card's ref names one card: a second card with the same ref is
    # refused, so a ref never points at an older card.
    create_if_not_exists unique_index(:workshop_messages, [:approval_ref],
                           where: "kind = 'approval'",
                           name: :workshop_messages_one_card_a_ref
                         )

    constraint!(:workshop_messages, :workshop_messages_author,
      check:
        "(author_kind = 'user' AND kind IN ('text', 'answer')) OR " <>
          "(author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval'))"
    )

    constraint!(:workshop_messages, :workshop_messages_approval_state,
      check:
        "approval_state IS NULL OR approval_state IN ('pending', 'approved', 'declined', 'withdrawn')"
    )

    create_if_not_exists table(:workshop_files, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :message_id, references(:workshop_messages, type: :bigint, on_delete: :delete_all)
      add :content_type, :text, null: false
      add :size, :integer, null: false
      add :width, :integer, null: false
      add :height, :integer, null: false
      add :bytes, :binary, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    create_if_not_exists index(:workshop_files, [:message_id])
    create_if_not_exists index(:workshop_files, [:inserted_at])

    create_if_not_exists table(:workshop_reads, primary_key: false) do
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :last_read_message_id, :bigint, null: false
    end

    create_if_not_exists table(:workshop_releases, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :version, :text, null: false
      add :number, :bigint, null: false
      add :sha, :text, null: false
      add :body, :text, null: false
      add :thread_ids, {:array, :bigint}, null: false, default: []
      add :shipped_at, :utc_datetime_usec, null: false
      add :inserted_at, :utc_datetime_usec, null: false
      add :updated_at, :utc_datetime_usec, null: false
    end

    create_if_not_exists unique_index(:workshop_releases, [:version])
    create_if_not_exists unique_index(:workshop_releases, [:number])

    constraint!(:workshop_releases, :workshop_releases_sha, check: "sha ~ '^[0-9a-f]{40}$'")

    constraint!(:workshop_releases, :workshop_releases_version, check: "version ~ '^v[0-9]+$'")
  end

  def down do
    drop_if_exists table(:workshop_releases)
    drop_if_exists table(:workshop_reads)
    drop_if_exists table(:workshop_files)
    drop_if_exists table(:workshop_messages)
    drop_if_exists table(:workshop_threads)
    drop_if_exists index(:users, [:workshop_role], name: :users_one_workshop_owner)
    execute("ALTER TABLE users DROP CONSTRAINT IF EXISTS users_workshop_role_known")

    alter table(:users) do
      remove_if_exists :workshop_role, :text
    end
  end

  @doc """
  The host's users table's role column and its check: the catalog is read
  first, and a statement is issued only for what is missing, so a users
  table that already holds both sees no DDL and no lock. When both are
  missing they are added in one statement (ACCESS EXCLUSIVE: no rewrite,
  one pass to check the all-null column). The catalog is read for the
  `users` that `to_regclass` resolves, never another schema's.
  """
  def role_column do
    column? = exists?("SELECT 1 FROM pg_attribute
       WHERE attrelid = to_regclass('users') AND attname = 'workshop_role' AND NOT attisdropped")

    check? = exists?("SELECT 1 FROM pg_constraint
       WHERE conname = 'users_workshop_role_known' AND conrelid = to_regclass('users')")

    case {column?, check?} do
      {true, true} ->
        :ok

      {false, _} ->
        execute(
          "ALTER TABLE users ADD COLUMN workshop_role text, " <>
            "ADD CONSTRAINT users_workshop_role_known CHECK (#{@role_check})"
        )

      {true, false} ->
        execute(
          "ALTER TABLE users ADD CONSTRAINT users_workshop_role_known CHECK (#{@role_check})"
        )
    end
  end

  @doc """
  One owner at most (the one account whose tap approves): v1's unique
  partial index, made only where it is missing (SHARE on `users`, one
  pass). Left out by a call that goes on to v2, which drops it.
  """
  def owner_index do
    if not exists?("SELECT 1 FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid
            WHERE x.indrelid = to_regclass('users') AND i.relname = 'users_one_workshop_owner'") do
      create unique_index(:users, [:workshop_role],
               where: "workshop_role = 'owner'",
               name: :users_one_workshop_owner
             )
    end
  end

  defp exists?(sql), do: repo().query!(sql, []).rows != []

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
