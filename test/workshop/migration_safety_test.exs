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

  @write ~r/\b(?:INSERT\s+INTO|(?<!ON\s)UPDATE|DELETE\s+FROM|TRUNCATE(?:\s+TABLE)?)\s+(?:ONLY\s+)?"?(?:public"?\."?)?([A-Za-z_][A-Za-z0-9_]*)/i

  defp writes_outside_workshop(statements) do
    for sql <- statements,
        [_, table] <- Regex.scan(@write, sql),
        not String.starts_with?(table, "workshop_"),
        do: {table, sql}
  end

  @names_users ~r/\busers\b|users_one_workshop_owner|users_workshop_role_known/

  defp naming_users(statements), do: Enum.filter(statements, &(&1 =~ @names_users))

  # ---- the exact contact with users ----

  @role_check "workshop_role IS NULL OR workshop_role IN ('owner', 'member')"

  @catalog_column "SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'workshop_role'"
  @catalog_check "SELECT 1 FROM pg_constraint WHERE conname = 'users_workshop_role_known' AND conrelid = 'public.users'::regclass"

  # From an empty database to the newest version: the catalog is read,
  # the column and its check are added in one statement (no one-owner
  # index: v2 would drop it), and each new table's foreign keys reference
  # users(id).
  @users_from_empty [
    @catalog_column,
    @catalog_check,
    "ALTER TABLE users ADD COLUMN workshop_role text, ADD CONSTRAINT users_workshop_role_known CHECK (#{@role_check})",
    ~s{CREATE TABLE IF NOT EXISTS "workshop_threads" ("id" bigserial, "title" text NOT NULL, "created_by" uuid, CONSTRAINT "workshop_threads_created_by_fkey" FOREIGN KEY ("created_by") REFERENCES "users"("id") ON DELETE SET NULL, "archived_at" timestamp, "last_message_at" timestamp NOT NULL, "status_state" text, "status_text" text, "status_at" timestamp, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_messages" ("id" bigserial, "thread_id" bigint NOT NULL, CONSTRAINT "workshop_messages_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE CASCADE, "author_kind" text NOT NULL, "user_id" uuid, CONSTRAINT "workshop_messages_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE SET NULL, "author_role" text, "kind" text NOT NULL, "body" text DEFAULT '' NOT NULL, "replies" text[] DEFAULT ARRAY[]::text[] NOT NULL, "approval_title" text, "approval_ref" text, "approval_state" text, "answered_by" uuid, CONSTRAINT "workshop_messages_answered_by_fkey" FOREIGN KEY ("answered_by") REFERENCES "users"("id") ON DELETE SET NULL, "answered_at" timestamp, "answered_role" text, "answer_of" bigint, CONSTRAINT "workshop_messages_answer_of_fkey" FOREIGN KEY ("answer_of") REFERENCES "workshop_messages"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, "spent_at" timestamp, "withdrawn_at" timestamp, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_reads" ("user_id" uuid, CONSTRAINT "workshop_reads_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "thread_id" bigint, CONSTRAINT "workshop_reads_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE CASCADE, "last_read_message_id" bigint NOT NULL, PRIMARY KEY ("user_id","thread_id"))},
    ~s{DROP INDEX IF EXISTS "users_one_workshop_owner"},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_tags" ("message_id" bigint, CONSTRAINT "workshop_tags_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "workshop_messages"("id") ON DELETE CASCADE, "user_id" uuid, CONSTRAINT "workshop_tags_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "written" text NOT NULL, PRIMARY KEY ("message_id","user_id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_reactions" ("message_id" bigint, CONSTRAINT "workshop_reactions_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "workshop_messages"("id") ON DELETE CASCADE, "user_id" uuid, CONSTRAINT "workshop_reactions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "reaction" text NOT NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("message_id","user_id","reaction"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agents" ("id" bigserial, "kind" text NOT NULL, "user_id" uuid, CONSTRAINT "workshop_agents_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE SET NULL, "token_hash" bytea NOT NULL, "inserted_at" timestamp NOT NULL, "revoked_at" timestamp, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_prefs" ("user_id" uuid, CONSTRAINT "workshop_agent_prefs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "route" text NOT NULL, "updated_at" timestamp NOT NULL, PRIMARY KEY ("user_id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_requests" ("id" bigserial, "user_id" uuid NOT NULL, CONSTRAINT "workshop_agent_requests_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "state" text NOT NULL, "decided_by" uuid, CONSTRAINT "workshop_agent_requests_decided_by_fkey" FOREIGN KEY ("decided_by") REFERENCES "users"("id") ON DELETE SET NULL, "decided_at" timestamp, "agent_id" bigint, CONSTRAINT "workshop_agent_requests_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_events" ("id" bigserial, "kind" text NOT NULL, "actor_id" uuid, CONSTRAINT "workshop_agent_events_actor_id_fkey" FOREIGN KEY ("actor_id") REFERENCES "users"("id") ON DELETE SET NULL, "subject_id" uuid, CONSTRAINT "workshop_agent_events_subject_id_fkey" FOREIGN KEY ("subject_id") REFERENCES "users"("id") ON DELETE SET NULL, "agent_id" bigint, CONSTRAINT "workshop_agent_events_agent_id_fkey" FOREIGN KEY ("agent_id") REFERENCES "workshop_agents"("id") ON DELETE SET NULL, "inserted_at" timestamp NOT NULL, PRIMARY KEY ("id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_agent_event_reads" ("user_id" uuid, CONSTRAINT "workshop_agent_event_reads_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "last_event_id" bigint NOT NULL, PRIMARY KEY ("user_id"))},
    ~s{CREATE TABLE IF NOT EXISTS "workshop_pins" ("user_id" uuid, CONSTRAINT "workshop_pins_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "users"("id") ON DELETE CASCADE, "thread_id" bigint, CONSTRAINT "workshop_pins_thread_id_fkey" FOREIGN KEY ("thread_id") REFERENCES "workshop_threads"("id") ON DELETE CASCADE, "pinned_at" timestamp NOT NULL, PRIMARY KEY ("user_id","thread_id"))}
  ]

  # From the adopted reference shape to the newest version: v1 does not
  # run; v2 drops the one-owner index; the later tables reference users(id).
  @users_from_adopted Enum.drop(@users_from_empty, 6)

  test "every statement up/1 issues: no row written outside workshop_*, users named exactly as listed, host rows unchanged" do
    # From an empty database.
    {db, _} = fresh("workshop_test_audit_empty")
    users(db)
    seed_host(db)
    before = sums(db, "t.id, t.name")
    statements = audit(fn -> migrate(db, fn -> Workshop.Migration.up(version: 8) end) end)

    assert version(db) == "8"
    assert writes_outside_workshop(statements) == []
    refute Enum.any?(statements, &(&1 =~ "host_orders"))
    assert naming_users(statements) == @users_from_empty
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

    statements = audit(fn -> migrate(ref, fn -> Workshop.Migration.up(version: 8) end) end)
    assert version(ref) == "8"
    assert writes_outside_workshop(statements) == []
    refute Enum.any?(statements, &(&1 =~ "host_orders"))
    assert naming_users(statements) == @users_from_adopted
    assert sums(ref) == before

    # A refused down changes nothing either.
    assert_raise DataError, fn ->
      migrate_down(ref, fn -> Workshop.Migration.down(version: 1) end)
    end

    assert version(ref) == "8"
    assert sums(ref) == before

    # An existing host at v8: up is a no-op that only reads.
    again = audit(fn -> migrate(ref, fn -> Workshop.Migration.up(version: 8) end) end)
    assert Enum.all?(again, &String.starts_with?(&1, "SELECT")), inspect(again)
    assert sums(ref) == before
  end

  test "v1 over a users table that already holds the role column and its check issues no DDL on users" do
    {db, _} = fresh("workshop_test_audit_role_there")
    users(db)
    q(db, "ALTER TABLE users ADD COLUMN workshop_role text")

    q(
      db,
      "ALTER TABLE users ADD CONSTRAINT users_workshop_role_known CHECK (#{@role_check})"
    )

    statements = audit(fn -> migrate(db, fn -> Workshop.Migration.up(version: 8) end) end)
    users_ddl = naming_users(statements) -- [@catalog_column, @catalog_check]

    refute Enum.any?(users_ddl, &String.starts_with?(&1, "ALTER TABLE users")), inspect(users_ddl)
    assert users_ddl == Enum.drop(@users_from_empty, 3)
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
        migrate(ref, fn -> Workshop.Migration.up(version: 8) end)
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
      Workshop.Migration.up(version: 8)
    end)

    {lib, _} = fresh("workshop_test_adopt_lib")
    users(lib)
    migrate(lib, fn -> Workshop.Migration.up(version: 8) end)
    assert version(two) == "8"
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

    assert message =~ "  workshop_messages:\n    missing column withdrawn_at timestamp null"
  end

  test "adopt refuses a wrong type, with the diff" do
    message =
      drifted(
        "workshop_test_adopt_type",
        "ALTER TABLE workshop_threads ALTER COLUMN title TYPE varchar(200)"
      )

    assert message =~
             "  workshop_threads:\n    column title: expected title text not null, found title varchar not null"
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

  defp at_v8_with_data(name) do
    {db, _} = fresh(name)
    users(db)
    migrate(db, fn -> Workshop.Migration.up(version: 8) end)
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
    db = at_v8_with_data("workshop_test_down_refused")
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
    assert version(db) == "8"
    assert {shape(db), sums(db)} == before

    # Only exactly true drops data.
    for value <- ["true", 1, :yes] do
      assert_raise DataError, fn ->
        migrate_down(db, fn -> Workshop.Migration.down(version: 1, drop_data: value) end)
      end
    end

    # v8's own table is empty: v8 alone goes down.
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
    db = at_v8_with_data("workshop_test_down_pins")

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
    assert version(db) == "8"

    {empty, _} = fresh("workshop_test_down_empty")
    users(empty)
    migrate(empty, fn -> Workshop.Migration.up(version: 8) end)
    migrate_down(empty, fn -> Workshop.Migration.down(version: 1) end)
    assert version(empty) == :none
  end

  # ---- locks ----

  test "lock_timeout is set with SET LOCAL before the first statement, 5s by default" do
    cases = [{[], "5s"}, {[lock_timeout: "250ms"], "250ms"}, {[lock_timeout: 1500], "1500"}]

    for {{opts, want}, i} <- Enum.with_index(cases) do
      {db, _} = fresh("workshop_test_lock_set#{i}")
      users(db)

      statements =
        audit(fn -> migrate(db, fn -> Workshop.Migration.up([version: 8] ++ opts) end) end)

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
        migrate(db, fn -> Workshop.Migration.up(version: 8, lock_timeout: "200ms") end)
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
        migrate(db, fn -> Workshop.Migration.up(version: 8) end, CallOutside)
      end

    assert error.message =~ "must run inside the host migration's transaction"
    assert version(db) == :none
  end
end
