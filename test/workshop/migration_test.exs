defmodule Workshop.MigrationTest do
  @moduledoc """
  `Workshop.Migration` on databases of its own: a fresh one gets v1 and
  `down` takes it all away again; v1 is exactly the shape the original
  app's five migrations made (columns, defaults, indexes, checks, foreign
  keys), and runs over such a database as a no-op that only records the
  version.
  """
  use ExUnit.Case, async: false

  alias Workshop.MigrationRepo, as: Repo

  defp fresh(db) do
    config =
      Workshop.TestRepo.config()
      |> Keyword.merge(database: db, pool: DBConnection.ConnectionPool, pool_size: 2)

    _ = Ecto.Adapters.Postgres.storage_down(config)
    :ok = Ecto.Adapters.Postgres.storage_up(config)
    {:ok, pid} = Repo.start_link(Keyword.put(config, :name, nil))
    Repo.put_dynamic_repo(pid)

    on_exit(fn ->
      Process.exit(pid, :normal)
      Process.sleep(50)
      Ecto.Adapters.Postgres.storage_down(config)
    end)

    pid
  end

  defp run(pid, migrations, direction, opts \\ [all: true]) do
    Ecto.Migrator.run(Repo, migrations, direction, opts ++ [dynamic_repo: pid, log: false])
  end

  defp q(pid, sql) do
    Repo.put_dynamic_repo(pid)
    Repo.query!(sql, []).rows
  end

  @tables ~w(users workshop_threads workshop_messages workshop_files workshop_reads workshop_releases)

  defp shape(pid) do
    tables = Enum.map_join(@tables, ",", &"'#{&1}'")

    %{
      columns:
        q(pid, """
        SELECT table_name, ordinal_position, column_name, data_type, udt_name, is_nullable, column_default
          FROM information_schema.columns WHERE table_schema = 'public' AND table_name IN (#{tables})
         ORDER BY table_name, ordinal_position
        """),
      indexes:
        q(pid, """
        SELECT tablename, indexname, indexdef FROM pg_indexes
         WHERE schemaname = 'public' AND tablename IN (#{tables}) ORDER BY indexname
        """),
      constraints:
        q(pid, """
        SELECT c.relname, k.conname, pg_get_constraintdef(k.oid) FROM pg_constraint k
          JOIN pg_class c ON c.oid = k.conrelid
         WHERE c.relname IN (#{tables}) ORDER BY k.conname
        """)
    }
  end

  defp version(pid),
    do: q(pid, "SELECT obj_description('public.workshop_threads'::regclass, 'pg_class')")

  test "a fresh database gets v1, and down reverses it" do
    pid = fresh("workshop_test_migration_fresh")
    run(pid, [{1, Workshop.UsersMigration}, {2, Workshop.LibraryMigration}], :up)
    assert version(pid) == [["1"]]

    tables =
      q(
        pid,
        "SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename LIKE 'workshop_%' ORDER BY 1"
      )

    assert tables == [
             ["workshop_files"],
             ["workshop_messages"],
             ["workshop_reads"],
             ["workshop_releases"],
             ["workshop_threads"]
           ]

    assert [["workshop_role"]] =
             q(
               pid,
               "SELECT column_name FROM information_schema.columns WHERE table_name = 'users' AND column_name = 'workshop_role'"
             )

    # Running it again is nothing.
    Repo.put_dynamic_repo(pid)
    assert Workshop.Migration.current_version() == 1

    run(pid, [{1, Workshop.UsersMigration}, {2, Workshop.LibraryMigration}], :down, to: 2)

    assert q(
             pid,
             "SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename LIKE 'workshop_%'"
           ) == []

    assert q(
             pid,
             "SELECT column_name FROM information_schema.columns WHERE table_name = 'users' AND column_name = 'workshop_role'"
           ) == []

    assert q(pid, "SELECT 1 FROM pg_constraint WHERE conname = 'users_workshop_role_known'") == []
    # And up again.
    run(pid, [{1, Workshop.UsersMigration}, {2, Workshop.LibraryMigration}], :up)
    assert version(pid) == [["1"]]
  end

  test "v1 is exactly the original app's shape, and a no-op over it" do
    ref = fresh("workshop_test_migration_ref")
    run(ref, [{0, Workshop.UsersMigration} | Workshop.ReferenceMigrations.all()], :up)
    reference = shape(ref)

    lib = fresh("workshop_test_migration_lib")
    run(lib, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigration}], :up)
    library = shape(lib)

    assert library.columns == reference.columns
    assert library.indexes == reference.indexes
    assert library.constraints == reference.constraints

    # Over the original app's tables: nothing made, nothing changed, the
    # version recorded.
    assert version(ref) == [[nil]]
    run(ref, [{6, Workshop.LibraryMigration}], :up)
    assert version(ref) == [["1"]]
    assert shape(ref) == reference
  end
end
