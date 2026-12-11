defmodule Workshop.MigrationSafetyTest do
  @moduledoc """
  What the migrations may do to a host's database (docs/host.md, "Adopting
  tables you already have", "What the migrations touch outside
  workshop_*"):

    * `adopt/1` records version 1 over tables a host made itself only when
      they are exactly v1's shape, and otherwise raises with what differs,
      table by table, changing nothing; `up/1` refuses such tables until
      they are adopted.
    * `down/1` refuses to drop a table holding rows or a column holding
      values (any account's role among them) unless `drop_data: true`, and
      changes nothing when it refuses.
    * Every statement `up/1` issues, from an empty database and from the
      adopted reference shape, is captured: none writes a row outside
      `workshop_*`, and those that name `users` are exactly the lists
      below. The host's users and an unrelated host table read the same,
      row for row, before and after.
    * `lock_timeout:` is set with `SET LOCAL` before the first statement,
      and a lock that cannot be had fails the migration whole.
  """
  use ExUnit.Case, async: false

  alias Workshop.Migration.{DataError, ShapeError}

  # The newest migration version: the one place this file names it.
  @newest 17
  alias Workshop.MigrationRepo, as: Repo

  # A host migration whose up and down are whatever the test puts here.
  defmodule Call do
    @moduledoc false
    use Ecto.Migration
    def up, do: :persistent_term.get({__MODULE__, :up}).()
    def down, do: :persistent_term.get({__MODULE__, :down}).()
  end

  # The same, outside a transaction.
  defmodule CallOutside do
    @moduledoc false
    use Ecto.Migration
    @disable_ddl_transaction true
    def up, do: :persistent_term.get({__MODULE__, :up}).()
    def down, do: :ok
  end

  @prefix [:workshop_audit]

  defp fresh(db) do
    db = db <> (System.get_env("MIX_TEST_PARTITION") || "")

    config =
      Workshop.TestRepo.config()
      |> Keyword.merge(
        database: db,
        pool: DBConnection.ConnectionPool,
        pool_size: 2,
        telemetry_prefix: @prefix
      )

    _ = Ecto.Adapters.Postgres.storage_down(config)
    :ok = Ecto.Adapters.Postgres.storage_up(config)
    {:ok, pid} = Repo.start_link(Keyword.put(config, :name, nil))
    Repo.put_dynamic_repo(pid)

    on_exit(fn ->
      Process.exit(pid, :normal)
      Process.sleep(50)
      Ecto.Adapters.Postgres.storage_down(config)
    end)

    {pid, config}
  end

  defp q(pid, sql) do
    Repo.put_dynamic_repo(pid)
    Repo.query!(sql, []).rows
  end

  defp one(pid, sql) do
    [[value]] = q(pid, sql)
    value
  end

  # Each call its own migration version, after the reference's.
  defp next, do: 1_000_000 + System.unique_integer([:positive, :monotonic])

  defp migrate(pid, fun, module \\ Call) do
    :persistent_term.put({module, :up}, fun)
    Repo.put_dynamic_repo(pid)
    :ok = Ecto.Migrator.up(Repo, next(), module, log: false, dynamic_repo: pid)
  end

  defp migrate_down(pid, fun) do
    v = next()
    :persistent_term.put({Call, :up}, fn -> :ok end)
    :persistent_term.put({Call, :down}, fun)
    Repo.put_dynamic_repo(pid)
    Ecto.Migrator.up(Repo, v, Call, log: false, dynamic_repo: pid)
    Ecto.Migrator.down(Repo, v, Call, log: false, dynamic_repo: pid)
  end

  # The host's users table, as the library assumes it.
  defp users(pid) do
    Ecto.Migrator.run(Repo, [{0, Workshop.UsersMigration}], :up,
      all: true,
      log: false,
      dynamic_repo: pid
    )
  end

  # A host that made the Workshop's tables itself: v1's shape, no version.
  defp reference(pid) do
    Ecto.Migrator.run(
      Repo,
      [{0, Workshop.UsersMigration} | Workshop.ReferenceMigrations.all()],
      :up,
      all: true,
      log: false,
      dynamic_repo: pid
    )
  end

  # The host's own rows: accounts, and a table the Workshop never names.
  defp seed_host(pid) do
    q(pid, """
    CREATE TABLE host_orders (
      id bigserial PRIMARY KEY,
      user_id uuid REFERENCES users(id),
      total integer NOT NULL,
      note text
    )
    """)

    q(pid, """
    INSERT INTO users (id, name)
    SELECT md5('person' || g)::uuid, 'person' || g FROM generate_series(1, 50) g
    """)

    q(pid, """
    INSERT INTO host_orders (user_id, total, note)
    SELECT id, length(name::text) * 7, 'order of ' || name FROM users
    """)
  end

  # Every row, every column (or the columns named), as one digest.
  defp sum(pid, table, row \\ "t") do
    one(
      pid,
      "SELECT md5(string_agg((#{row})::text, '|' ORDER BY (#{row})::text)) FROM #{table} t"
    )
  end

  defp sums(pid, users_row \\ "t"),
    do: %{users: sum(pid, "users", users_row), orders: sum(pid, "host_orders")}

  defp version(pid) do
    if one(pid, "SELECT to_regclass('public.workshop_threads') IS NOT NULL"),
      do: one(pid, "SELECT obj_description('public.workshop_threads'::regclass, 'pg_class')"),
      else: :none
  end

  # The whole public schema: tables, columns, constraints, indexes.
  defp shape(pid) do
    %{
      columns:
        q(pid, """
        SELECT table_name, column_name, udt_name, is_nullable, column_default
          FROM information_schema.columns WHERE table_schema = 'public'
         ORDER BY table_name, ordinal_position
        """),
      constraints:
        q(pid, """
        SELECT c.relname, k.conname, pg_get_constraintdef(k.oid) FROM pg_constraint k
          JOIN pg_class c ON c.oid = k.conrelid JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public' ORDER BY 1, 2
        """),
      indexes:
        q(
          pid,
          "SELECT tablename, indexname, indexdef FROM pg_indexes WHERE schemaname = 'public' ORDER BY 1, 2"
        )
    }
  end

  # ---- the statements a call issues ----

  defp audit(fun) do
    ref = :telemetry_test.attach_event_handlers(self(), [@prefix ++ [:query]])

    try do
      fun.()
    after
      :telemetry.detach(ref)
    end

    drain([])
  end

  defp drain(acc) do
    receive do
      {[:workshop_audit, :query], _, _, %{query: sql}} -> drain([normal(sql) | acc])
    after
      0 -> acc |> Enum.reverse() |> Enum.reject(&ecto_own?/1)
    end
  end

  defp normal(sql), do: sql |> String.replace(~r/\s+/, " ") |> String.trim()

  # The migrator's own bookkeeping, not the library's.
  defp ecto_own?(sql),
    do: sql =~ "schema_migrations" or String.downcase(sql) in ["begin", "commit", "rollback"]

  @write ~r/\b(?:INSERT\s+INTO|(?<!ON\s)UPDATE|DELETE\s+FROM|TRUNCATE(?:\s+TABLE)?|MERGE\s+INTO)\s+(?:ONLY\s+)?"?(?:public"?\."?)?([A-Za-z_][A-Za-z0-9_]*)/i

  @copy_from ~r/\bCOPY\s+"?(?:public"?\."?)?([A-Za-z_][A-Za-z0-9_]*)"?\s*(?:\([^)]*\))?\s+FROM\b/i

  defp writes_outside_workshop(statements) do
    for sql <- statements,
        [_, table] <- Regex.scan(@write, sql) ++ Regex.scan(@copy_from, sql),
        not String.starts_with?(table, "workshop_"),
        do: {table, sql}
  end

  @names_users ~r/\busers\b|users_one_workshop_owner|users_workshop_role_known/

  defp naming_users(statements), do: Enum.filter(statements, &(&1 =~ @names_users))

  # ---- the exact contact with users ----

  @role_check "workshop_role IS NULL OR workshop_role IN ('owner', 'member')"

  @catalog_column "SELECT 1 FROM pg_attribute WHERE attrelid = to_regclass('users') AND attname = 'workshop_role' AND NOT attisdropped"
  @catalog_check "SELECT 1 FROM pg_constraint WHERE conname = 'users_workshop_role_known' AND conrelid = to_regclass('users')"

  @alter_users "ALTER TABLE users ADD COLUMN workshop_role text, ADD CONSTRAINT users_workshop_role_known CHECK (#{@role_check})"
  @drop_index ~s{DROP INDEX IF EXISTS "users_one_workshop_owner"}

  # v1's tables, each with foreign keys to users(id): SHARE ROW EXCLUSIVE.
  @v1_tables [
    ~s{CREATE TABLE IF NOT EXISTS "workshop_threads" ("id" bigserial, "title" text NOT NULL, "created_by" uuid, CONSTRAINT "workshop_threads_created_by_fkey" FOREIGN KEY ("created_by") REFERENCES "users"("id") ON DELETE SET NULL, "archived_at" timestamp, "last_message_at" timestamp NOT NULL, "status_state" text, "status_text" text, "status_at" timestamp, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_messages" ("id" bigserial, "thread_id" bigint NOT NULL, CONSTRAINT "workshop_messages_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE CASCADE, "author_kind" text NOT NULL, "user_id" uuid, CONSTRAINT "workshop_messages_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE SET NULL, "author_role" text, "kind" text NOT NULL, "body" text DEFAULT '' NOT NULL, "replies" text[] DEFAULT ARRAY[]::text[] NOT NULL, "approval_title" text, "approval_ref" text, "approval_state" text, "answered_by" uuid, CONSTRAINT "workshop_messages_answered_by_fkey" FOREIGN KEY ("answered_by") REFERENCES "users"("id") ON DELETE SET NULL, "answered_at" timestamp, "answered_role" text, "answer_of" bigint, CONSTRAINT "workshop_messages_answer_of_fkey" FOREIGN KEY ("answer_of") REFERENCES "workshop_messages"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, "spent_at" timestamp, "withdrawn_at" timestamp, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_reads" ("user_id" uuid, CONSTRAINT "workshop_reads_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "thread_id" bigint, CONSTRAINT "workshop_reads_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE CASCADE, "last_read_message_id" bigint NOT NULL, PRIMARY KEY ("user_id","thread_id"))}
  ]

  # v3, v5, v7, v8 and v9's tables, the same.
  @later_tables [
    ~s{CREATE TABLE IF NOT EXISTS "workshop_tags" ("message_id" bigint, CONSTRAINT "workshop_tags_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "workshop_messages"("id") ON DELETE CASCADE, "user_id" uuid, CONSTRAINT "workshop_tags_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "written" text NOT NULL, PRIMARY KEY ("message_id","user_id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_reactions" ("message_id" bigint, CONSTRAINT "workshop_reactions_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "workshop_messages"("id") ON DELETE CASCADE, "user_id" uuid, CONSTRAINT "workshop_reactions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "reaction" text NOT NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("message_id","user_id","reaction"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agents" ("id" bigserial, "kind" text NOT NULL, "user_id" uuid, CONSTRAINT "workshop_agents_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE SET NULL, "token_hash" bytea NOT NULL, "inserted_at" timestamp NOT NULL, "revoked_at" timestamp, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_prefs" ("user_id" uuid, CONSTRAINT "workshop_agent_prefs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "route" text NOT NULL, "updated_at" timestamp NOT NULL, PRIMARY KEY ("user_id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_requests" ("id" bigserial, "user_id" uuid NOT NULL, CONSTRAINT "workshop_agent_requests_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "state" text NOT NULL, "decided_by" uuid, CONSTRAINT "workshop_agent_requests_decided_by_fkey" FOREIGN KEY ("decided_by") REFERENCES "users"("id") ON DELETE SET NULL, "decided_at" timestamp, "agent_id" bigint, CONSTRAINT "workshop_agent_requests_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_events" ("id" bigserial, "kind" text NOT NULL, "actor_id" uuid, CONSTRAINT "workshop_agent_events_actor_id_fkey" FOREIGN KEY ("actor_id") REFERENCES "users"("id") ON DELETE SET NULL, "subject_id" uuid, CONSTRAINT "workshop_agent_events_subject_id_fkey" FOREIGN KEY ("subject_id") REFERENCES "users"("id") ON DELETE SET NULL, "agent_id" bigint, CONSTRAINT "workshop_agent_events_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_event_reads" ("user_id" uuid, CONSTRAINT "workshop_agent_event_reads_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "last_event_id" bigint NOT NULL, PRIMARY KEY ("user_id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_pins" ("user_id" uuid, CONSTRAINT "workshop_pins_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "thread_id" bigint, CONSTRAINT "workshop_pins_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE CASCADE, "pinned_at" timestamp NOT NULL, PRIMARY KEY ("user_id","thread_id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_telegram" ("user_id" uuid, CONSTRAINT "workshop_telegram_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "token_box" bytea NOT NULL, "bot_username" text NOT NULL, "chat_id" bigint, "code_hash" bytea, "code_expires_at" timestamp, "enabled" boolean DEFAULT true NOT NULL, "excerpt" boolean DEFAULT false NOT NULL, "problem" text, "updated_at" timestamp NOT NULL, PRIMARY KEY ("user_id"))},
    # v10, the truths: five statements naming users, on purpose (docs/host.md,
    # "Facts (v10)"): thirteen foreign keys to users(id) among them.
    ~S{CREATE TABLE IF NOT EXISTS "workshop_truths" ("id" bigserial, "line" text NOT NULL, "use_when" text NOT NULL, "body" text, "state" text NOT NULL, "valid_from" timestamp NOT NULL, "valid_until" timestamp, "replaces_id" bigint, CONSTRAINT "workshop_truths_replaces_id_fkey" FOREIGN KEY ("replaces_id") REFERENCES "workshop_truths"("id"), "retired_reason" text, "thread_id" bigint, CONSTRAINT "workshop_truths_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE SET NULL, "message_id" bigint, CONSTRAINT "workshop_truths_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "workshop_messages"("id") ON DELETE SET NULL, "author_kind" text NOT NULL, "agent_id" bigint, CONSTRAINT "workshop_truths_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "author_person" uuid, CONSTRAINT "workshop_truths_author_person_fkey" FOREIGN KEY ("author_person") REFERENCES "users"("id") ON DELETE SET NULL, "asked_by" uuid, CONSTRAINT "workshop_truths_asked_by_fkey" FOREIGN KEY ("asked_by") REFERENCES "users"("id") ON DELETE SET NULL, "asked_message_id" bigint, CONSTRAINT "workshop_truths_asked_message_id_fkey" FOREIGN KEY ("asked_message_id") REFERENCES "workshop_messages"("id") ON DELETE SET NULL, "confirmed_at" timestamp, "confirmed_by" uuid, CONSTRAINT "workshop_truths_confirmed_by_fkey" FOREIGN KEY ("confirmed_by") REFERENCES "users"("id") ON DELETE SET NULL, "confirmed_role" text, "reviewed_at" timestamp, "reviewed_by" uuid, CONSTRAINT "workshop_truths_reviewed_by_fkey" FOREIGN KEY ("reviewed_by") REFERENCES "users"("id") ON DELETE SET NULL, "pinned_at" timestamp, "pinned_by" uuid, CONSTRAINT "workshop_truths_pinned_by_fkey" FOREIGN KEY ("pinned_by") REFERENCES "users"("id") ON DELETE SET NULL, "ended_by_kind" text, "ended_by" uuid, CONSTRAINT "workshop_truths_ended_by_fkey" FOREIGN KEY ("ended_by") REFERENCES "users"("id") ON DELETE SET NULL, "ended_agent_id" bigint, CONSTRAINT "workshop_truths_ended_agent_id_fkey" FOREIGN KEY ("ended_agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "boots" bigint DEFAULT 0 NOT NULL, "finds" bigint DEFAULT 0 NOT NULL, "gets" bigint DEFAULT 0 NOT NULL, "cites" bigint DEFAULT 0 NOT NULL, "builder_cites" bigint DEFAULT 0 NOT NULL, "last_used_at" timestamp, "erased_at" timestamp, "inserted_at" timestamp NOT NULL, "search" tsvector GENERATED ALWAYS AS (setweight(to_tsvector('english'::regconfig, line), 'A') || setweight(to_tsvector('english'::regconfig, use_when), 'B') || setweight(to_tsvector('english'::regconfig, coalesce(body, '')), 'C')) STORED, PRIMARY KEY ("id"))},
    ~S{CREATE TABLE IF NOT EXISTS "workshop_truth_links" ("id" bigserial, "from_id" bigint NOT NULL, CONSTRAINT "workshop_truth_links_from_id_fkey" FOREIGN KEY ("from_id") REFERENCES "workshop_truths"("id"), "to_id" bigint NOT NULL, CONSTRAINT "workshop_truth_links_to_id_fkey" FOREIGN KEY ("to_id") REFERENCES "workshop_truths"("id"), "note" text NOT NULL, "by_kind" text NOT NULL, "agent_id" bigint, CONSTRAINT "workshop_truth_links_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "by_person" uuid, CONSTRAINT "workshop_truth_links_by_person_fkey" FOREIGN KEY ("by_person") REFERENCES "users"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~S{CREATE TABLE IF NOT EXISTS "workshop_truth_disputes" ("id" bigserial, "truth_id" bigint NOT NULL, CONSTRAINT "workshop_truth_disputes_truth_id_fkey" FOREIGN KEY ("truth_id") REFERENCES "workshop_truths"("id"), "thread_id" bigint, CONSTRAINT "workshop_truth_disputes_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE SET NULL, "opened_kind" text NOT NULL, "opened_by" uuid, CONSTRAINT "workshop_truth_disputes_opened_by_fkey" FOREIGN KEY ("opened_by") REFERENCES "users"("id") ON DELETE SET NULL, "opened_agent_id" bigint, CONSTRAINT "workshop_truth_disputes_opened_agent_id_fkey" FOREIGN KEY ("opened_agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "opened_person" uuid, CONSTRAINT "workshop_truth_disputes_opened_person_fkey" FOREIGN KEY ("opened_person") REFERENCES "users"("id") ON DELETE SET NULL, "reason" text, "state" text NOT NULL, "outcome" text, "resolved_by" uuid, CONSTRAINT "workshop_truth_disputes_resolved_by_fkey" FOREIGN KEY ("resolved_by") REFERENCES "users"("id") ON DELETE SET NULL, "resolved_at" timestamp, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~S{CREATE TABLE IF NOT EXISTS "workshop_truth_events" ("id" bigserial, "kind" text NOT NULL, "truth_id" bigint NOT NULL, CONSTRAINT "workshop_truth_events_truth_id_fkey" FOREIGN KEY ("truth_id") REFERENCES "workshop_truths"("id"), "thread_id" bigint, CONSTRAINT "workshop_truth_events_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE SET NULL, "actor_id" uuid, CONSTRAINT "workshop_truth_events_actor_id_fkey" FOREIGN KEY ("actor_id") REFERENCES "users"("id") ON DELETE SET NULL, "actor_kind" text, "actor_agent_id" bigint, CONSTRAINT "workshop_truth_events_actor_agent_id_fkey" FOREIGN KEY ("actor_agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "actor_person" uuid, CONSTRAINT "workshop_truth_events_actor_person_fkey" FOREIGN KEY ("actor_person") REFERENCES "users"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~S{CREATE TABLE IF NOT EXISTS "workshop_truth_event_reads" ("user_id" uuid, CONSTRAINT "workshop_truth_event_reads_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "last_event_id" bigint NOT NULL, PRIMARY KEY ("user_id"))},
    # v12, docs: two statements naming users (docs/host.md, "Docs (v12)"):
    # three foreign keys to users(id) between them.
    ~S<CREATE TABLE IF NOT EXISTS "workshop_docs" ("id" bigserial, "base_id" bigint NOT NULL, "version" integer NOT NULL, "superseded" boolean DEFAULT false NOT NULL, "slug" text NOT NULL, "title" text NOT NULL, "summary" text, "body" text NOT NULL, "tags" text[] DEFAULT '{}'::text[] NOT NULL, "orientation" boolean DEFAULT false NOT NULL, "why" text NOT NULL, "actor_kind" text NOT NULL, "actor_role" text, "actor_user" uuid, CONSTRAINT "workshop_docs_actor_user_fkey" FOREIGN KEY ("actor_user") REFERENCES "users"("id") ON DELETE SET NULL, "actor_agent" bigint, CONSTRAINT "workshop_docs_actor_agent_fkey" FOREIGN KEY ("actor_agent") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "actor_person" uuid, CONSTRAINT "workshop_docs_actor_person_fkey" FOREIGN KEY ("actor_person") REFERENCES "users"("id") ON DELETE SET NULL, "deleted_at" timestamp, "inserted_at" timestamp NOT NULL, "search" tsvector GENERATED ALWAYS AS (setweight(to_tsvector('english'::regconfig, title), 'A') || setweight(to_tsvector('english'::regconfig, coalesce(summary, '')), 'B') || setweight(to_tsvector('english'::regconfig, body), 'C')) STORED, PRIMARY KEY ("id"))>,
    ~S{CREATE TABLE IF NOT EXISTS "workshop_doc_tags" ("id" bigserial, "slug" text NOT NULL, "description" text NOT NULL, "color" text NOT NULL, "created_by" uuid, CONSTRAINT "workshop_doc_tags_created_by_fkey" FOREIGN KEY ("created_by") REFERENCES "users"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, "updated_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    # v13, saved queries: one statement naming users, two foreign keys.
    ~S<CREATE TABLE IF NOT EXISTS "workshop_queries" ("id" bigserial, "base_id" bigint NOT NULL, "version" integer NOT NULL, "superseded" boolean DEFAULT false NOT NULL, "name" text NOT NULL, "description" text NOT NULL, "sql" text NOT NULL, "why" text NOT NULL, "actor_kind" text NOT NULL, "actor_role" text, "actor_user" uuid, CONSTRAINT "workshop_queries_actor_user_fkey" FOREIGN KEY ("actor_user") REFERENCES "users"("id") ON DELETE SET NULL, "actor_agent" bigint, CONSTRAINT "workshop_queries_actor_agent_fkey" FOREIGN KEY ("actor_agent") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "actor_person" uuid, CONSTRAINT "workshop_queries_actor_person_fkey" FOREIGN KEY ("actor_person") REFERENCES "users"("id") ON DELETE SET NULL, "deleted_at" timestamp, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))>,
    # v14, saved views: one statement naming users, one foreign key.
    ~S<CREATE TABLE IF NOT EXISTS "workshop_doc_views" ("id" bigserial, "slug" text NOT NULL, "name" text NOT NULL, "tags" text[] DEFAULT '{}'::text[] NOT NULL, "edited_days" integer, "group_by" text, "sort" text DEFAULT 'recent' NOT NULL, "layout" text DEFAULT 'list' NOT NULL, "updated_kind" text NOT NULL, "updated_by" uuid, CONSTRAINT "workshop_doc_views_updated_by_fkey" FOREIGN KEY ("updated_by") REFERENCES "users"("id") ON DELETE SET NULL, "updated_agent" bigint, CONSTRAINT "workshop_doc_views_updated_agent_fkey" FOREIGN KEY ("updated_agent") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, "updated_at" timestamp NOT NULL, PRIMARY KEY ("id"))>
  ]

  # From an empty database to the newest version: the catalog is read (at
  # once, so first); then, before anything takes a weaker lock on users,
  # the statements that take ACCESS EXCLUSIVE on it: the role column and
  # its check in one statement (no one-owner index: v2 would drop it), and
  # v2's drop (a no-op here); then the Workshop's tables.
  @users_from_empty [@catalog_column, @catalog_check, @alter_users, @drop_index] ++
                      @v1_tables ++ @later_tables

  # From the adopted reference shape: v1 does not run; v2 drops the
  # one-owner index first, then the later tables reference users(id).
  @users_from_adopted [@drop_index] ++ @later_tables

  @catalog_owner_index "SELECT 1 FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid WHERE x.indrelid = to_regclass('users') AND i.relname = 'users_one_workshop_owner'"

  @owner_index ~s{CREATE UNIQUE INDEX "users_one_workshop_owner" ON "users" ("workshop_role") WHERE workshop_role = 'owner'}

  # v1's down, last in down(version: 1).
  @users_down_v1 [
    @drop_index,
    "ALTER TABLE users DROP CONSTRAINT IF EXISTS users_workshop_role_known",
    ~s{ALTER TABLE "users" DROP COLUMN IF EXISTS "workshop_role"}
  ]

  # down(version: 1) without drop_data: users locked SHARE before its
  # count, then v1's down.
  @users_down_counted [
                        "LOCK TABLE users IN SHARE MODE",
                        "SELECT count(*) FROM users WHERE workshop_role IS NOT NULL"
                      ] ++ @users_down_v1

  # Every DO block the migrations issue (empty database to the newest), as text:
  # each only adds a check to a Workshop table that has none of that name.
  # No EXECUTE, nothing built at run time.
  @do_blocks [
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_author' AND conrelid = to_regclass('workshop_messages')) THEN ALTER TABLE workshop_messages ADD CONSTRAINT workshop_messages_author CHECK ((author_kind = 'user' AND kind IN ('text', 'answer')) OR (author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_approval_state' AND conrelid = to_regclass('workshop_messages')) THEN ALTER TABLE workshop_messages ADD CONSTRAINT workshop_messages_approval_state CHECK (approval_state IS NULL OR approval_state IN ('pending', 'approved', 'declined', 'withdrawn')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_releases_sha' AND conrelid = to_regclass('workshop_releases')) THEN ALTER TABLE workshop_releases ADD CONSTRAINT workshop_releases_sha CHECK (sha ~ '^[0-9a-f]{40}$'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_releases_version' AND conrelid = to_regclass('workshop_releases')) THEN ALTER TABLE workshop_releases ADD CONSTRAINT workshop_releases_version CHECK (version ~ '^v[0-9]+$'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_aside' AND conrelid = to_regclass('workshop_messages')) THEN ALTER TABLE workshop_messages ADD CONSTRAINT workshop_messages_aside CHECK (NOT aside OR (author_kind = 'user' AND kind = 'text')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_agents_kind' AND conrelid = to_regclass('workshop_agents')) THEN ALTER TABLE workshop_agents ADD CONSTRAINT workshop_agents_kind CHECK (kind IN ('builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_agents_token_hash' AND conrelid = to_regclass('workshop_agents')) THEN ALTER TABLE workshop_agents ADD CONSTRAINT workshop_agents_token_hash CHECK (octet_length(token_hash) = 32); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_author' AND conrelid = to_regclass('workshop_messages') AND pg_get_constraintdef(oid) LIKE '%handover%') THEN ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author, ADD CONSTRAINT workshop_messages_author CHECK ((author_kind = 'user' AND kind IN ('text', 'answer')) OR (author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval', 'handover'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_agent' AND conrelid = to_regclass('workshop_messages')) THEN ALTER TABLE workshop_messages ADD CONSTRAINT workshop_messages_agent CHECK (agent_id IS NULL OR (author_kind = 'agent' AND kind IN ('text', 'status', 'handover'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_handover' AND conrelid = to_regclass('workshop_messages')) THEN ALTER TABLE workshop_messages ADD CONSTRAINT workshop_messages_handover CHECK ((kind = 'handover') = (handover_ref IS NOT NULL) AND (kind <> 'handover' OR agent_id IS NOT NULL)); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_agent_prefs_route' AND conrelid = to_regclass('workshop_agent_prefs')) THEN ALTER TABLE workshop_agent_prefs ADD CONSTRAINT workshop_agent_prefs_route CHECK (route IN ('auto', 'mine', 'main')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_agent_requests_state' AND conrelid = to_regclass('workshop_agent_requests')) THEN ALTER TABLE workshop_agent_requests ADD CONSTRAINT workshop_agent_requests_state CHECK (state IN ('pending', 'approved', 'declined', 'revealed', 'void')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_agent_events_kind' AND conrelid = to_regclass('workshop_agent_events')) THEN ALTER TABLE workshop_agent_events ADD CONSTRAINT workshop_agent_events_kind CHECK (kind IN ('added', 'requested', 'approved', 'declined', 'removed', 'cancelled')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_author' AND conrelid = to_regclass('workshop_messages') AND pg_get_constraintdef(oid) LIKE '%move%') THEN ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author, ADD CONSTRAINT workshop_messages_author CHECK ((author_kind = 'user' AND kind IN ('text', 'answer', 'move')) OR (author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval', 'handover'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_move' AND conrelid = to_regclass('workshop_messages')) THEN ALTER TABLE workshop_messages ADD CONSTRAINT workshop_messages_move CHECK (move_agent_id IS NULL OR kind = 'move'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_state' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_state CHECK (state IN ('active', 'disputed', 'retired', 'replaced')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_line' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_line CHECK (char_length(line) BETWEEN 1 AND 200 AND strpos(line, E'\n') = 0); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_use_when' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_use_when CHECK (char_length(use_when) BETWEEN 1 AND 120 AND strpos(use_when, E'\n') = 0); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_body' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_body CHECK (body IS NULL OR (char_length(body) <= 1200 AND octet_length(body) <= 4800)); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_valid_until' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_valid_until CHECK ((valid_until IS NULL) = (state IN ('active', 'disputed'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_retired_reason' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_retired_reason CHECK ((retired_reason IS NOT NULL) = (state = 'retired') AND (retired_reason IS NULL OR char_length(retired_reason) BETWEEN 1 AND 200)); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_author_kind' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_author_kind CHECK (author_kind IN ('deployer', 'builder', 'seed') AND (agent_id IS NULL OR author_kind = 'builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_ended_by_kind' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_ended_by_kind CHECK (ended_by_kind IS NULL OR ended_by_kind IN ('user', 'agent')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truths_confirmed_role' AND conrelid = to_regclass('workshop_truths')) THEN ALTER TABLE workshop_truths ADD CONSTRAINT workshop_truths_confirmed_role CHECK (confirmed_role IS NULL OR confirmed_role IN ('owner', 'member')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_tags_tag' AND conrelid = to_regclass('workshop_truth_tags')) THEN ALTER TABLE workshop_truth_tags ADD CONSTRAINT workshop_truth_tags_tag CHECK (tag ~ '^[a-z0-9][a-z0-9:-]{0,31}$'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_links_note' AND conrelid = to_regclass('workshop_truth_links')) THEN ALTER TABLE workshop_truth_links ADD CONSTRAINT workshop_truth_links_note CHECK (char_length(note) BETWEEN 1 AND 120 AND strpos(note, E'\n') = 0); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_links_not_self' AND conrelid = to_regclass('workshop_truth_links')) THEN ALTER TABLE workshop_truth_links ADD CONSTRAINT workshop_truth_links_not_self CHECK (from_id <> to_id); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_links_by_kind' AND conrelid = to_regclass('workshop_truth_links')) THEN ALTER TABLE workshop_truth_links ADD CONSTRAINT workshop_truth_links_by_kind CHECK (by_kind IN ('deployer', 'builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_disputes_state' AND conrelid = to_regclass('workshop_truth_disputes')) THEN ALTER TABLE workshop_truth_disputes ADD CONSTRAINT workshop_truth_disputes_state CHECK (state IN ('flagged', 'dismissed', 'promoted', 'open', 'resolved') AND (outcome IS NULL OR outcome IN ('kept', 'withdrawn', 'replaced', 'retired')) AND (state = 'resolved') = (outcome IS NOT NULL) AND opened_kind IN ('user', 'deployer', 'builder') AND (state IN ('flagged', 'dismissed', 'promoted')) = (opened_kind = 'builder') AND (reason IS NULL OR char_length(reason) <= 2000) AND (opened_kind <> 'builder' OR reason IS NULL OR char_length(reason) <= 300)); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_events_kind' AND conrelid = to_regclass('workshop_truth_events')) THEN ALTER TABLE workshop_truth_events ADD CONSTRAINT workshop_truth_events_kind CHECK (kind IN ('disputed', 'flagged', 'resolved', 'pin_dropped')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_events_actor_kind' AND conrelid = to_regclass('workshop_truth_events')) THEN ALTER TABLE workshop_truth_events ADD CONSTRAINT workshop_truth_events_actor_kind CHECK (actor_kind IS NULL OR actor_kind IN ('user', 'deployer', 'builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_truth_cites_by_kind' AND conrelid = to_regclass('workshop_truth_cites')) THEN ALTER TABLE workshop_truth_cites ADD CONSTRAINT workshop_truth_cites_by_kind CHECK (by_kind IN ('deployer', 'builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_author' AND conrelid = to_regclass('workshop_messages') AND pg_get_constraintdef(oid) LIKE '%dispute%') THEN ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_author, ADD CONSTRAINT workshop_messages_author CHECK ((author_kind = 'user' AND kind IN ('text', 'answer', 'move', 'dispute')) OR (author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval', 'handover', 'truth', 'dispute'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_agent' AND conrelid = to_regclass('workshop_messages') AND pg_get_constraintdef(oid) LIKE '%truth%') THEN ALTER TABLE workshop_messages DROP CONSTRAINT IF EXISTS workshop_messages_agent, ADD CONSTRAINT workshop_messages_agent CHECK (agent_id IS NULL OR (author_kind = 'agent' AND kind IN ('text', 'status', 'handover', 'truth', 'dispute'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_messages_truth' AND conrelid = to_regclass('workshop_messages')) THEN ALTER TABLE workshop_messages ADD CONSTRAINT workshop_messages_truth CHECK ((kind IN ('truth', 'dispute')) = (truth_id IS NOT NULL)); END IF; END $$
    """,
    # v11: v1's release sha check widened to 40 or 64 hex, on workshop_releases alone.
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_releases_sha' AND conrelid = to_regclass('workshop_releases') AND pg_get_constraintdef(oid) LIKE '%{64}%') THEN ALTER TABLE workshop_releases DROP CONSTRAINT IF EXISTS workshop_releases_sha, ADD CONSTRAINT workshop_releases_sha CHECK (sha ~ '^([0-9a-f]{40}|[0-9a-f]{64})$'); END IF; END $$
    """,
    # v12: the docs' checks, on workshop_docs and workshop_doc_tags alone.
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_version' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_version CHECK (version >= 1); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_actor_role' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_actor_role CHECK (actor_role IS NULL OR (actor_kind = 'user' AND actor_role IN ('owner', 'member'))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_slug' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_slug CHECK (slug ~ '^[a-z0-9][a-z0-9-]{0,59}$'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_title' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_title CHECK (char_length(title) BETWEEN 1 AND 200 AND title !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_summary' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_summary CHECK (summary IS NULL OR (char_length(summary) BETWEEN 1 AND 255 AND summary !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_body' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_body CHECK (char_length(body) <= 100000 AND octet_length(body) <= 400000); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_tags' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_tags CHECK (cardinality(tags) <= 16); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_why' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_why CHECK (char_length(why) BETWEEN 1 AND 500 AND why !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_actor_kind' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_actor_kind CHECK (actor_kind IN ('user', 'deployer', 'builder', 'library')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_orientation_kept' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_orientation_kept CHECK (NOT (orientation AND deleted_at IS NOT NULL)); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_tags_slug' AND conrelid = to_regclass('workshop_doc_tags')) THEN ALTER TABLE workshop_doc_tags ADD CONSTRAINT workshop_doc_tags_slug CHECK (slug ~ '^[a-z0-9][a-z0-9-]{0,31}(:[a-z0-9][a-z0-9-]{0,31})?$'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_tags_description' AND conrelid = to_regclass('workshop_doc_tags')) THEN ALTER TABLE workshop_doc_tags ADD CONSTRAINT workshop_doc_tags_description CHECK (char_length(description) BETWEEN 1 AND 280 AND description !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_tags_color' AND conrelid = to_regclass('workshop_doc_tags')) THEN ALTER TABLE workshop_doc_tags ADD CONSTRAINT workshop_doc_tags_color CHECK (color IN ('grey', 'blue', 'green', 'amber', 'red', 'pink', 'violet', 'ink')); END IF; END $$
    """,
    # v13: the saved queries' checks, on workshop_queries alone.
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_queries_version' AND conrelid = to_regclass('workshop_queries')) THEN ALTER TABLE workshop_queries ADD CONSTRAINT workshop_queries_version CHECK (version >= 1); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_queries_name' AND conrelid = to_regclass('workshop_queries')) THEN ALTER TABLE workshop_queries ADD CONSTRAINT workshop_queries_name CHECK (name ~ '^[a-z][a-z0-9-]{0,39}$'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_queries_description' AND conrelid = to_regclass('workshop_queries')) THEN ALTER TABLE workshop_queries ADD CONSTRAINT workshop_queries_description CHECK (char_length(description) BETWEEN 1 AND 280 AND description !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_queries_sql' AND conrelid = to_regclass('workshop_queries')) THEN ALTER TABLE workshop_queries ADD CONSTRAINT workshop_queries_sql CHECK (char_length(sql) BETWEEN 1 AND 10000); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_queries_why' AND conrelid = to_regclass('workshop_queries')) THEN ALTER TABLE workshop_queries ADD CONSTRAINT workshop_queries_why CHECK (char_length(why) BETWEEN 1 AND 500 AND why !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_queries_actor_kind' AND conrelid = to_regclass('workshop_queries')) THEN ALTER TABLE workshop_queries ADD CONSTRAINT workshop_queries_actor_kind CHECK (actor_kind IN ('user', 'deployer', 'builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_queries_actor_role' AND conrelid = to_regclass('workshop_queries')) THEN ALTER TABLE workshop_queries ADD CONSTRAINT workshop_queries_actor_role CHECK (actor_role IS NULL OR (actor_kind = 'user' AND actor_role IN ('owner', 'member'))); END IF; END $$
    """,
    # v14: the saved views' checks, on workshop_doc_views alone.
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_views_slug' AND conrelid = to_regclass('workshop_doc_views')) THEN ALTER TABLE workshop_doc_views ADD CONSTRAINT workshop_doc_views_slug CHECK (slug ~ '^[a-z0-9][a-z0-9-]{0,39}$'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_views_name' AND conrelid = to_regclass('workshop_doc_views')) THEN ALTER TABLE workshop_doc_views ADD CONSTRAINT workshop_doc_views_name CHECK (char_length(name) BETWEEN 1 AND 60 AND name !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_views_shape' AND conrelid = to_regclass('workshop_doc_views')) THEN ALTER TABLE workshop_doc_views ADD CONSTRAINT workshop_doc_views_shape CHECK (cardinality(tags) <= 16 AND (edited_days IS NULL OR edited_days BETWEEN 1 AND 365) AND (group_by IS NULL OR group_by ~ '^[a-z0-9][a-z0-9-]{0,31}$') AND sort IN ('recent', 'title') AND layout IN ('list', 'board') AND updated_kind IN ('user', 'deployer', 'builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_tags_position' AND conrelid = to_regclass('workshop_doc_tags')) THEN ALTER TABLE workshop_doc_tags ADD CONSTRAINT workshop_doc_tags_position CHECK (position IS NULL OR position BETWEEN 0 AND 999); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_docs_questions' AND conrelid = to_regclass('workshop_docs')) THEN ALTER TABLE workshop_docs ADD CONSTRAINT workshop_docs_questions CHECK (cardinality(questions) <= 20 AND array_to_string(questions, '') !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_mentions_source' AND conrelid = to_regclass('workshop_doc_mentions')) THEN ALTER TABLE workshop_doc_mentions ADD CONSTRAINT workshop_doc_mentions_source CHECK ((message_id IS NOT NULL AND thread_id IS NOT NULL AND release_id IS NULL) OR (release_id IS NOT NULL AND message_id IS NULL AND thread_id IS NULL)); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_doc_events_shape' AND conrelid = to_regclass('workshop_doc_events')) THEN ALTER TABLE workshop_doc_events ADD CONSTRAINT workshop_doc_events_shape CHECK (change IN ('created', 'updated', 'retagged', 'deleted') AND changes >= 1 AND char_length(why) BETWEEN 1 AND 500 AND actor_kind IN ('deployer', 'builder')); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_forms_shape' AND conrelid = to_regclass('workshop_forms')) THEN ALTER TABLE workshop_forms ADD CONSTRAINT workshop_forms_shape CHECK (state IN ('open', 'answered', 'withdrawn') AND jsonb_typeof(questions) = 'array' AND jsonb_array_length(questions) BETWEEN 1 AND 10 AND (intro IS NULL OR (char_length(intro) BETWEEN 1 AND 280 AND intro !~ '[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]')) AND ((state = 'answered') = (answers IS NOT NULL AND answered_at IS NOT NULL)) AND ((state = 'withdrawn') = (withdrawn_at IS NOT NULL))); END IF; END $$
    """,
    ~S"""
    DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_grids_shape' AND conrelid = to_regclass('workshop_grids')) THEN ALTER TABLE workshop_grids ADD CONSTRAINT workshop_grids_shape CHECK (cardinality(variants) BETWEEN 1 AND 6 AND cardinality(pages) BETWEEN 1 AND 12 AND jsonb_typeof(cells) = 'array'); END IF; END $$
    """
  ]

  defp users_exclusive?(sql), do: sql =~ ~r/^ALTER TABLE "?users"? / or sql == @drop_index

  # A statement that takes a weaker lock on users: a foreign key to it
  # (SHARE ROW EXCLUSIVE), an index on it (SHARE).
  defp users_weaker?(sql),
    do: sql =~ ~s{REFERENCES "users"} or sql =~ ~r/^CREATE (UNIQUE )?INDEX .* ON "?users"? /

  # No statement taking a lock on users precedes one taking ACCESS
  # EXCLUSIVE on it: the transaction never asks for a stronger lock on
  # users than one it holds, so it cannot deadlock with an app transaction
  # that read users and then writes it.
  defp assert_users_exclusive_first(statements) do
    exclusive = for {s, i} <- Enum.with_index(statements), users_exclusive?(s), do: i
    weaker = for {s, i} <- Enum.with_index(statements), users_weaker?(s), do: i

    if exclusive != [] and weaker != [] do
      assert Enum.max(exclusive) < Enum.min(weaker), inspect(statements, pretty: true)
    end
  end

  test "every statement up/1 issues: no row written outside workshop_*, users named exactly as listed, host rows unchanged" do
    # From an empty database.
    {db, _} = fresh("workshop_test_audit_empty")
    users(db)
    seed_host(db)
    before = sums(db, "t.id, t.name")
    statements = audit(fn -> migrate(db, fn -> Workshop.Migration.up(version: @newest) end) end)

    assert version(db) == "#{@newest}"
    assert writes_outside_workshop(statements) == []
    refute Enum.any?(statements, &(&1 =~ "host_orders"))
    assert naming_users(statements) == @users_from_empty
    assert_users_exclusive_first(statements)

    assert Enum.filter(statements, &String.starts_with?(&1, "DO")) ==
             Enum.map(@do_blocks, &String.trim/1)

    refute Enum.any?(statements, &(&1 =~ ~r/\bEXECUTE\b/i))
    assert sums(db, "t.id, t.name") == before
    assert one(db, "SELECT count(*) FROM users WHERE workshop_role IS NOT NULL") == 0

    # From the adopted reference shape, with roles held.
    {ref, _} = fresh("workshop_test_audit_adopted")
    reference(ref)
    seed_host(ref)
    q(ref, "UPDATE users SET workshop_role = 'owner' WHERE name = 'person1'")
    q(ref, "UPDATE users SET workshop_role = 'member' WHERE name IN ('person2', 'person3')")
    before = sums(ref)

    adopting = audit(fn -> migrate(ref, fn -> Workshop.Migration.adopt() end) end)
    assert version(ref) == "1"
    assert writes_outside_workshop(adopting) == []
    assert naming_users(adopting) == []

    assert Enum.reject(adopting, &String.starts_with?(&1, "SELECT")) == [
             "SET LOCAL lock_timeout = '5s'",
             "COMMENT ON TABLE public.workshop_threads IS '1'"
           ]

    statements = audit(fn -> migrate(ref, fn -> Workshop.Migration.up(version: @newest) end) end)
    assert version(ref) == "#{@newest}"
    assert writes_outside_workshop(statements) == []
    refute Enum.any?(statements, &(&1 =~ "host_orders"))
    assert naming_users(statements) == @users_from_adopted
    assert_users_exclusive_first(statements)

    assert List.last(statements) == "COMMENT ON TABLE public.workshop_threads IS '#{@newest}'"

    assert sums(ref) == before

    # A refused down changes nothing either.
    assert_raise DataError, fn ->
      migrate_down(ref, fn -> Workshop.Migration.down(version: 1) end)
    end

    assert version(ref) == "#{@newest}"
    assert sums(ref) == before

    # An existing host at the newest version: up is a no-op that only reads.
    again = audit(fn -> migrate(ref, fn -> Workshop.Migration.up(version: @newest) end) end)
    assert Enum.all?(again, &String.starts_with?(&1, "SELECT")), inspect(again)
    assert sums(ref) == before
  end

  test "v11 alone: one statement, on workshop_releases only; users never named" do
    {db, _} = fresh("workshop_test_audit_v11")
    users(db)
    seed_host(db)
    migrate(db, fn -> Workshop.Migration.up(version: 10) end)
    before = sums(db, "t.id, t.name")

    statements = audit(fn -> migrate(db, fn -> Workshop.Migration.up(version: 11) end) end)
    assert version(db) == "11"
    assert naming_users(statements) == []
    assert writes_outside_workshop(statements) == []

    assert Enum.reject(statements, &String.starts_with?(&1, "SELECT")) == [
             "SET LOCAL lock_timeout = '5s'",
             String.trim(Enum.find(@do_blocks, &(&1 =~ "{64}"))),
             "COMMENT ON TABLE public.workshop_threads IS '11'"
           ]

    assert sums(db, "t.id, t.name") == before
  end

  test "a call that stops at v2 still drops the one-owner index" do
    {ref, _} = fresh("workshop_test_audit_v2")
    reference(ref)
    migrate(ref, fn -> Workshop.Migration.adopt() end)
    statements = audit(fn -> migrate(ref, fn -> Workshop.Migration.up(version: 2) end) end)
    assert naming_users(statements) == [@drop_index]
    assert_users_exclusive_first(statements)

    assert one(
             ref,
             "SELECT count(*) FROM pg_indexes WHERE indexname = 'users_one_workshop_owner'"
           ) ==
             0
  end

  test "the short-lock pattern: adopt + up(2), then up(newest), each holding one kind of lock on users" do
    {ref, _} = fresh("workshop_test_two_step")
    reference(ref)
    seed_host(ref)
    before = sums(ref)

    one =
      audit(fn ->
        migrate(ref, fn ->
          Workshop.Migration.adopt()
          Workshop.Migration.up(version: 2)
        end)
      end)

    two = audit(fn -> migrate(ref, fn -> Workshop.Migration.up(version: @newest) end) end)

    # Transaction one: the index drop is its only contact with users.
    assert naming_users(one) == [@drop_index]
    # Transaction two: no ACCESS EXCLUSIVE on users, only foreign keys.
    refute Enum.any?(two, &users_exclusive?/1)
    assert naming_users(two) == @later_tables
    assert writes_outside_workshop(one ++ two) == []
    assert version(ref) == "#{@newest}"
    assert sums(ref) == before

    # The same end as one up(newest).
    {single, _} = fresh("workshop_test_two_step_single")
    reference(single)
    seed_host(single)

    migrate(single, fn ->
      Workshop.Migration.adopt()
      Workshop.Migration.up(version: @newest)
    end)

    assert shape(ref) == shape(single)
  end

  test "keep_one_owner_index: no ACCESS EXCLUSIVE on users; allow_several_owners drops it alone, once" do
    {ref, _} = fresh("workshop_test_keep_index")
    reference(ref)
    seed_host(ref)
    before = sums(ref)

    statements =
      audit(fn ->
        migrate(ref, fn ->
          Workshop.Migration.adopt()
          Workshop.Migration.up(version: @newest, keep_one_owner_index: true)
        end)
      end)

    assert version(ref) == "#{@newest}"
    assert naming_users(statements) == @later_tables
    refute Enum.any?(statements, &users_exclusive?/1)
    assert owner_index(ref) == 1
    assert sums(ref) == before

    # Re-runs, kept or not, change nothing: v2 is behind the database.
    for opts <- [[keep_one_owner_index: true], []] do
      again =
        audit(fn -> migrate(ref, fn -> Workshop.Migration.up([version: @newest] ++ opts) end) end)

      assert Enum.all?(again, &String.starts_with?(&1, "SELECT")), inspect(again)
      assert owner_index(ref) == 1
    end

    # The shape is the newest one plus v1's index.
    {lib, _} = fresh("workshop_test_keep_index_lib")
    users(lib)
    seed_host(lib)
    migrate(lib, fn -> Workshop.Migration.up(version: @newest) end)
    kept = shape(ref)
    assert Map.delete(kept, :indexes) == Map.delete(shape(lib), :indexes)

    assert Enum.reject(kept.indexes, fn [_, name, _] -> name == "users_one_workshop_owner" end) ==
             shape(lib).indexes

    # Allowing several owners: the drop, alone; then nothing.
    dropping = audit(fn -> migrate(ref, fn -> Workshop.Migration.allow_several_owners() end) end)
    assert naming_users(dropping) == [@catalog_owner_index, @drop_index]
    assert owner_index(ref) == 0
    assert version(ref) == "#{@newest}"
    assert shape(ref) == shape(lib)

    again = audit(fn -> migrate(ref, fn -> Workshop.Migration.allow_several_owners() end) end)
    assert Enum.all?(again, &String.starts_with?(&1, "SELECT")), inspect(again)

    # At version 1 it is v2: the drop and the stamp.
    {v1, _} = fresh("workshop_test_keep_index_v1")
    reference(v1)
    migrate(v1, fn -> Workshop.Migration.adopt() end)
    migrate(v1, fn -> Workshop.Migration.allow_several_owners() end)
    assert version(v1) == "2"
    assert owner_index(v1) == 0

    # From an empty database the index is made, after the tables (SHARE,
    # under the foreign keys' stronger lock already held).
    {empty, _} = fresh("workshop_test_keep_index_empty")
    users(empty)

    statements =
      audit(fn ->
        migrate(empty, fn ->
          Workshop.Migration.up(version: @newest, keep_one_owner_index: true)
        end)
      end)

    assert naming_users(statements) ==
             [@catalog_column, @catalog_check, @catalog_owner_index, @alter_users] ++
               @v1_tables ++ @later_tables ++ [@owner_index]

    assert_users_exclusive_first(statements)
    assert owner_index(empty) == 1

    assert_raise ArgumentError, fn ->
      migrate(empty, fn -> Workshop.Migration.up(keep_one_owner_index: "yes") end)
    end
  end

  defp owner_index(pid),
    do: one(pid, "SELECT count(*) FROM pg_indexes WHERE indexname = 'users_one_workshop_owner'")

  test "the down paths: no row written outside workshop_*, users named exactly as listed, locks before counts" do
    {db, _} = fresh("workshop_test_audit_down")
    users(db)
    seed_host(db)
    migrate(db, fn -> Workshop.Migration.up(version: @newest) end)
    before = sums(db, "t.id, t.name")

    # Counted (nothing held): every table locked before any count.
    statements = audit(fn -> migrate_down(db, fn -> Workshop.Migration.down(version: 1) end) end)
    assert version(db) == :none
    assert writes_outside_workshop(statements) == []
    refute Enum.any?(statements, &(&1 =~ "host_orders"))
    assert naming_users(statements) == @users_down_counted

    locks =
      for {s, i} <- Enum.with_index(statements), String.starts_with?(s, "LOCK TABLE"), do: i

    first_count = Enum.find_index(statements, &String.starts_with?(&1, "SELECT count(*)"))
    assert length(locks) == 31
    assert Enum.max(locks) < first_count
    assert sums(db, "t.id, t.name") == before

    # With drop_data: true over data: the same drops, no lock or count.
    migrate(db, fn -> Workshop.Migration.up(version: @newest) end)
    q(db, "UPDATE users SET workshop_role = 'owner' WHERE name = 'person1'")

    statements =
      audit(fn ->
        migrate_down(db, fn -> Workshop.Migration.down(version: 1, drop_data: true) end)
      end)

    assert version(db) == :none
    assert writes_outside_workshop(statements) == []
    refute Enum.any?(statements, &(&1 =~ "host_orders"))
    assert naming_users(statements) == @users_down_v1
    assert sums(db, "t.id, t.name") == before
  end

  test "the write audit sees MERGE, COPY FROM and writes inside a DO block" do
    assert writes_outside_workshop([
             "MERGE INTO users u USING x ON true WHEN MATCHED THEN DELETE"
           ]) !=
             []

    assert writes_outside_workshop(["COPY host_orders (id) FROM STDIN"]) != []
    assert writes_outside_workshop(["COPY workshop_pins FROM STDIN"]) == []
    assert writes_outside_workshop(["COPY host_orders TO STDOUT"]) == []
    assert writes_outside_workshop(["DO $$ BEGIN UPDATE users SET name = 'x'; END $$"]) != []
  end

  test "v1 over a users table that already holds the role column and its check issues no DDL on users" do
    {db, _} = fresh("workshop_test_audit_role_there")
    users(db)
    q(db, "ALTER TABLE users ADD COLUMN workshop_role text")

    q(
      db,
      "ALTER TABLE users ADD CONSTRAINT users_workshop_role_known CHECK (#{@role_check})"
    )

    statements = audit(fn -> migrate(db, fn -> Workshop.Migration.up(version: @newest) end) end)
    users_ddl = naming_users(statements) -- [@catalog_column, @catalog_check]

    refute Enum.any?(users_ddl, &String.starts_with?(&1, "ALTER TABLE users")), inspect(users_ddl)
    assert users_ddl == [@drop_index] ++ @v1_tables ++ @later_tables
  end

  test "a decoy schema's same-named objects never make a check be skipped" do
    {db, _} = fresh("workshop_test_decoy_schema")
    users(db)
    q(db, "CREATE SCHEMA decoy")
    q(db, "CREATE TABLE decoy.users (id uuid PRIMARY KEY, workshop_role text)")

    q(
      db,
      "ALTER TABLE decoy.users ADD CONSTRAINT users_workshop_role_known CHECK (#{@role_check})"
    )

    q(db, "CREATE UNIQUE INDEX users_one_workshop_owner ON decoy.users (workshop_role)")
    q(db, "CREATE TABLE decoy.workshop_messages (kind text)")

    for name <-
          ~w(workshop_messages_author workshop_messages_approval_state workshop_messages_aside workshop_messages_agent workshop_messages_handover workshop_messages_move) do
      q(db, "ALTER TABLE decoy.workshop_messages ADD CONSTRAINT #{name} CHECK (true)")
    end

    q(db, "CREATE TABLE decoy.workshop_releases (sha text)")
    q(db, "ALTER TABLE decoy.workshop_releases ADD CONSTRAINT workshop_releases_sha CHECK (true)")

    migrate(db, fn -> Workshop.Migration.up(version: 1) end)
    migrate(db, fn -> Workshop.Migration.up(version: @newest) end)

    {lib, _} = fresh("workshop_test_decoy_lib")
    users(lib)
    migrate(lib, fn -> Workshop.Migration.up(version: 1) end)
    migrate(lib, fn -> Workshop.Migration.up(version: @newest) end)

    assert public_shape(db) == public_shape(lib)
  end

  defp public_shape(pid) do
    %{
      columns:
        q(pid, """
        SELECT table_name, column_name, udt_name, is_nullable, column_default
          FROM information_schema.columns WHERE table_schema = 'public'
         ORDER BY table_name, ordinal_position
        """),
      constraints:
        q(pid, """
        SELECT c.relname, k.conname, pg_get_constraintdef(k.oid) FROM pg_constraint k
          JOIN pg_class c ON c.oid = k.conrelid JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public' ORDER BY 1, 2
        """),
      indexes:
        q(
          pid,
          "SELECT tablename, indexname, indexdef FROM pg_indexes WHERE schemaname = 'public' ORDER BY 1, 2"
        )
    }
  end

  # ---- adopt ----

  test "adopt over the reference shape records v1 and touches nothing else; up then runs v2.." do
    {ref, _} = fresh("workshop_test_adopt_ref")
    reference(ref)
    seed_host(ref)
    before = shape(ref)
    rows = sums(ref)

    # up refuses tables it did not make until they are adopted.
    error =
      assert_raise ShapeError, fn ->
        migrate(ref, fn -> Workshop.Migration.up(version: @newest) end)
      end

    assert error.message =~ "with no version recorded"
    assert error.message =~ "Workshop.Migration.adopt()"
    assert version(ref) == nil
    assert shape(ref) == before

    migrate(ref, fn -> Workshop.Migration.adopt() end)
    assert version(ref) == "1"
    assert shape(ref) == before
    assert sums(ref) == rows

    # Again: already the library's, nothing to do.
    migrate(ref, fn -> Workshop.Migration.adopt() end)
    assert version(ref) == "1"

    # adopt then up in one host migration, as docs/host.md shows it, lands
    # where a fresh database does.
    {two, _} = fresh("workshop_test_adopt_two")
    reference(two)

    migrate(two, fn ->
      Workshop.Migration.adopt()
      Workshop.Migration.up(version: @newest)
    end)

    {lib, _} = fresh("workshop_test_adopt_lib")
    users(lib)
    migrate(lib, fn -> Workshop.Migration.up(version: @newest) end)
    assert version(two) == "#{@newest}"
    assert shape(two) == shape(lib)
  end

  test "adopt over nothing refuses, and says to run up" do
    {db, _} = fresh("workshop_test_adopt_empty")
    users(db)

    error =
      assert_raise ShapeError, fn -> migrate(db, fn -> Workshop.Migration.adopt() end) end

    assert error.message =~ "there is no workshop_threads table to adopt"
    assert error.message =~ "Workshop.Migration.up/1"
    assert version(db) == :none
  end

  # Drift on a reference database: adopt raises with the diff and changes
  # nothing, rows or shape.
  defp drifted(name, drift) do
    {db, _} = fresh(name)
    reference(db)
    seed_host(db)
    Enum.each(List.wrap(drift), &q(db, &1))
    before = {shape(db), sums(db)}

    error =
      assert_raise ShapeError, fn -> migrate(db, fn -> Workshop.Migration.adopt() end) end

    assert error.message =~ "the tables here are not the Workshop's version 1"
    assert error.message =~ "nothing was changed"
    assert version(db) == nil
    assert {shape(db), sums(db)} == before
    error.message
  end

  test "adopt refuses a missing column, with the diff" do
    message =
      drifted(
        "workshop_test_adopt_missing",
        "ALTER TABLE workshop_messages DROP COLUMN withdrawn_at"
      )

    assert message =~
             "  workshop_messages:\n    missing column withdrawn_at timestamp without time zone null"
  end

  test "adopt refuses a wrong type, with the diff" do
    message =
      drifted(
        "workshop_test_adopt_type",
        "ALTER TABLE workshop_threads ALTER COLUMN title TYPE varchar(200)"
      )

    assert message =~
             "  workshop_threads:\n    column title: expected title text not null, found title character varying(200) not null"
  end

  test "adopt compares full types, modifiers included" do
    message =
      drifted(
        "workshop_test_adopt_typmod",
        "ALTER TABLE workshop_messages ALTER COLUMN answered_at TYPE timestamp(3)"
      )

    assert message =~
             "column answered_at: expected answered_at timestamp without time zone null, " <>
               "found answered_at timestamp(3) without time zone null"
  end

  # Marking an index invalid writes the catalog: a superuser's (test_helper.exs).
  @tag :pg_superuser
  test "adopt refuses an invalid index" do
    message =
      drifted("workshop_test_adopt_invalid", [
        "CREATE INDEX host_files_by_size ON workshop_files (size)",
        "UPDATE pg_index SET indisvalid = false " <>
          "WHERE indexrelid = 'public.host_files_by_size'::regclass"
      ])

    assert message =~
             "  workshop_files:\n    index host_files_by_size is invalid (an interrupted build)"
  end

  test "adopt refuses a host table's foreign key into a Workshop table" do
    message =
      drifted(
        "workshop_test_adopt_fk_in",
        "ALTER TABLE host_orders ADD COLUMN thread_id bigint " <>
          "REFERENCES workshop_threads(id) ON DELETE CASCADE"
      )

    assert message =~
             "  workshop_threads:\n    foreign key host_orders_thread_id_fkey on public.host_orders references it"

    assert message =~ "a delete here could reach that table's rows"
  end

  test "adopt refuses a trigger, a rule and row level security on a Workshop table" do
    message =
      drifted("workshop_test_adopt_hooks", [
        "CREATE FUNCTION host_touch() RETURNS trigger LANGUAGE plpgsql AS " <>
          "$$ BEGIN UPDATE host_orders SET note = 'touched'; RETURN NEW; END $$",
        "CREATE TRIGGER host_on_message AFTER INSERT ON workshop_messages " <>
          "FOR EACH ROW EXECUTE FUNCTION host_touch()",
        "CREATE RULE host_on_release AS ON DELETE TO workshop_releases DO ALSO " <>
          "DELETE FROM host_orders",
        "ALTER TABLE workshop_reads ENABLE ROW LEVEL SECURITY",
        "CREATE POLICY host_own_reads ON workshop_reads USING (true)"
      ])

    assert message =~ "  workshop_messages:\n    trigger host_on_message: not the library's"
    assert message =~ "  workshop_releases:\n    rule host_on_release: not the library's"
    assert message =~ "    row level security is enabled"
    assert message =~ "    row level security policy host_own_reads"
  end

  test "adopt allows a view that reads the Workshop's tables, and names it" do
    {db, _} = fresh("workshop_test_adopt_view")
    reference(db)
    q(db, "CREATE VIEW host_thread_titles AS SELECT id, title FROM workshop_threads")

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        migrate(db, fn -> Workshop.Migration.adopt() end)
      end)

    assert version(db) == "1"

    assert log =~
             "Views that read these tables (allowed; they only read): public.host_thread_titles"

    # And it is named in a refusal too.
    {two, _} = fresh("workshop_test_adopt_view_refused")
    reference(two)
    q(two, "CREATE VIEW host_thread_titles AS SELECT id, title FROM workshop_threads")
    q(two, "ALTER TABLE workshop_messages DROP COLUMN spent_at")

    error =
      assert_raise ShapeError, fn -> migrate(two, fn -> Workshop.Migration.adopt() end) end

    assert error.message =~ "public.host_thread_titles"
  end

  test "adopt refuses a missing constraint, with the diff" do
    message =
      drifted(
        "workshop_test_adopt_constraint",
        "ALTER TABLE workshop_releases DROP CONSTRAINT workshop_releases_sha"
      )

    assert message =~
             "  workshop_releases:\n    missing constraint workshop_releases_sha CHECK ((sha ~ '^[0-9a-f]{40}$'::text))"
  end

  test "adopt reports every difference, table by table" do
    message =
      drifted("workshop_test_adopt_many", [
        "ALTER TABLE users DROP CONSTRAINT users_workshop_role_known",
        "ALTER TABLE workshop_files ADD COLUMN caption text",
        "CREATE UNIQUE INDEX workshop_files_caption ON workshop_files (caption)",
        "ALTER TABLE workshop_reads DROP CONSTRAINT workshop_reads_user_id_fkey",
        "CREATE TABLE workshop_pins (user_id uuid, thread_id bigint)"
      ])

    assert message =~ "  users:\n    missing constraint users_workshop_role_known CHECK"
    assert message =~ "  workshop_files:\n    extra column caption text null"
    refute message =~ "Views that read"
    assert message =~ "    extra unique index workshop_files_caption: CREATE UNIQUE INDEX"
    assert message =~ "  workshop_reads:\n    missing constraint workshop_reads_user_id_fkey"

    assert message =~
             "  workshop_pins:\n    exists already, and a later version of the library makes it"
  end

  test "adopt allows a host's own non-unique index, and a one-owner index already dropped" do
    {db, _} = fresh("workshop_test_adopt_allowed")
    reference(db)
    q(db, "CREATE INDEX host_messages_by_kind ON workshop_messages (kind)")
    q(db, "DROP INDEX users_one_workshop_owner")
    q(db, "CREATE INDEX host_users_by_name ON users (lower(name::text))")
    migrate(db, fn -> Workshop.Migration.adopt() end)
    assert version(db) == "1"
  end

  # ---- down ----

  defp at_newest_with_data(name) do
    {db, _} = fresh(name)
    users(db)
    migrate(db, fn -> Workshop.Migration.up(version: @newest) end)
    seed_host(db)
    q(db, "UPDATE users SET workshop_role = 'owner' WHERE name = 'person1'")

    q(
      db,
      "INSERT INTO workshop_threads (title, last_message_at, inserted_at) VALUES ('t', now(), now())"
    )

    q(
      db,
      "INSERT INTO workshop_messages (thread_id, author_kind, kind, body, inserted_at) " <>
        "SELECT id, 'agent', 'text', 'kept', now() FROM workshop_threads"
    )

    db
  end

  test "down refuses to drop data, naming the tables and counts, and changes nothing" do
    db = at_newest_with_data("workshop_test_down_refused")
    before = {shape(db), sums(db)}

    error =
      assert_raise DataError, fn ->
        migrate_down(db, fn -> Workshop.Migration.down(version: 1) end)
      end

    assert error.message =~ "Workshop.Migration.down(version: 1) refused: it would delete data"
    assert error.message =~ "nothing was changed"
    assert error.message =~ "  workshop_threads: 1 row\n"
    assert error.message =~ "  workshop_messages: 1 row\n"
    assert error.message =~ "  users.workshop_role: 1 row would lose a value"
    assert error.message =~ "`def down, do: :ok`"
    assert error.message =~ "drop_data: true"
    refute error.message =~ "workshop_pins"
    assert version(db) == "#{@newest}"
    assert {shape(db), sums(db)} == before

    # Only exactly true drops data.
    for value <- ["true", 1, :yes] do
      assert_raise DataError, fn ->
        migrate_down(db, fn -> Workshop.Migration.down(version: 1, drop_data: value) end)
      end
    end

    # The pins (v8), the Telegram (v9) and the truths (v10) hold nothing: all go down.
    migrate_down(db, fn -> Workshop.Migration.down(version: 8) end)
    assert version(db) == "7"

    migrate_down(db, fn -> Workshop.Migration.down(version: 1, drop_data: true) end)
    assert version(db) == :none

    assert one(
             db,
             "SELECT count(*) FROM information_schema.columns WHERE column_name = 'workshop_role'"
           ) == 0

    assert sum(db, "host_orders") == elem(before, 1).orders
  end

  test "down refuses a version whose own table holds rows; an empty Workshop goes down" do
    db = at_newest_with_data("workshop_test_down_pins")

    q(
      db,
      "INSERT INTO workshop_pins (user_id, thread_id, pinned_at) " <>
        "SELECT u.id, t.id, now() FROM users u, workshop_threads t WHERE u.name = 'person1'"
    )

    error =
      assert_raise DataError, fn ->
        migrate_down(db, fn -> Workshop.Migration.down(version: 8) end)
      end

    assert error.message =~ "down(version: 8) refused"
    assert error.message =~ "  workshop_pins: 1 row\n"
    refute error.message =~ "workshop_threads"
    assert version(db) == "#{@newest}"

    # v9's own table: an owner's Telegram is data its down would lose.
    q(
      db,
      "INSERT INTO workshop_telegram (user_id, token_box, bot_username, updated_at) " <>
        "SELECT id, '\\x01'::bytea, 'a_bot', now() FROM users WHERE name = 'person1'"
    )

    error =
      assert_raise DataError, fn ->
        migrate_down(db, fn -> Workshop.Migration.down(version: 9) end)
      end

    assert error.message =~ "down(version: 9) refused"
    assert error.message =~ "  workshop_telegram: 1 row\n"
    refute error.message =~ "workshop_pins"
    assert version(db) == "#{@newest}"

    {empty, _} = fresh("workshop_test_down_empty")
    users(empty)
    migrate(empty, fn -> Workshop.Migration.up(version: @newest) end)
    migrate_down(empty, fn -> Workshop.Migration.down(version: 1) end)
    assert version(empty) == :none
  end

  test "a version out of range is refused before anything" do
    {db, _} = fresh("workshop_test_version_range")
    users(db)
    migrate(db, fn -> Workshop.Migration.up(version: @newest) end)

    for bad <- [0, -1, @newest + 1, "1", nil] do
      error =
        assert_raise ArgumentError, fn ->
          migrate_down(db, fn -> Workshop.Migration.down(version: bad) end)
        end

      assert error.message =~ "version must be an integer from 1 to #{@newest}"

      assert_raise ArgumentError, fn ->
        migrate(db, fn -> Workshop.Migration.up(version: bad) end)
      end
    end

    assert version(db) == "#{@newest}"
  end

  # ---- locks ----

  test "lock_timeout is set with SET LOCAL before the first statement, 5s by default" do
    cases = [{[], "5s"}, {[lock_timeout: "250ms"], "250ms"}, {[lock_timeout: 1500], "1500"}]

    for {{opts, want}, i} <- Enum.with_index(cases) do
      {db, _} = fresh("workshop_test_lock_set#{i}")
      users(db)

      statements =
        audit(fn -> migrate(db, fn -> Workshop.Migration.up([version: @newest] ++ opts) end) end)

      [first_change | _] = Enum.reject(statements, &String.starts_with?(&1, "SELECT"))
      assert first_change == "SET LOCAL lock_timeout = '#{want}'"
    end

    {db, _} = fresh("workshop_test_lock_bad")
    users(db)

    assert_raise ArgumentError, fn ->
      migrate(db, fn -> Workshop.Migration.up(lock_timeout: "5s'; DROP TABLE users; --") end)
    end

    assert version(db) == :none
  end

  test "a lock that cannot be had in time fails the migration whole" do
    {db, config} = fresh("workshop_test_lock_wait")
    reference(db)
    migrate(db, fn -> Workshop.Migration.adopt() end)
    before = shape(db)

    # Another session holds users, as a busy host might.
    {:ok, conn} =
      Postgrex.start_link(Keyword.take(config, [:hostname, :username, :password, :database]))

    parent = self()

    holder =
      spawn(fn ->
        Postgrex.transaction(conn, fn c ->
          Postgrex.query!(c, "LOCK TABLE users IN SHARE MODE", [])
          send(parent, :locked)

          receive do
            :release -> :ok
          end
        end)

        send(parent, :released)
      end)

    assert_receive :locked, 5_000

    error =
      assert_raise Postgrex.Error, fn ->
        migrate(db, fn -> Workshop.Migration.up(version: @newest, lock_timeout: "200ms") end)
      end

    assert error.postgres.code == :lock_not_available
    send(holder, :release)
    assert_receive :released, 5_000
    GenServer.stop(conn)

    # Nothing of v2.. was applied.
    assert version(db) == "1"
    assert shape(db) == before
  end

  test "outside the migration's transaction it refuses before doing anything" do
    {db, _} = fresh("workshop_test_no_transaction")
    users(db)

    error =
      assert_raise RuntimeError, fn ->
        migrate(db, fn -> Workshop.Migration.up(version: @newest) end, CallOutside)
      end

    assert error.message =~ "must run inside the host migration's transaction"
    assert version(db) == :none
  end
end
