defmodule Workshop.MigrationTest do
  @moduledoc """
  `Workshop.Migration` on databases of its own: a fresh one gets v1 and
  `down` takes it all away again; v1 is exactly the shape the original
  app's five migrations made (columns, defaults, indexes, checks, foreign
  keys), and `adopt/1` over such a database only records the version. v2
  is v1 without the one-owner index, over a fresh database or over v1; its
  down makes the index again while at most one owner exists, and refuses
  with a sentence when there are more. A down over data is refused unless
  `drop_data: true` (more in migration_safety_test.exs).
  """
  use ExUnit.Case, async: false

  # The newest migration version: the one place this file names it.
  @newest 15

  alias Workshop.MigrationRepo, as: Repo

  # Each run's own databases: the partition names them, as it names the
  # test database, so two checkouts running at once never drop each other's.
  defp fresh(db) do
    db = db <> (System.get_env("MIX_TEST_PARTITION") || "")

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
    assert Workshop.Migration.current_version() == @newest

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

  test "v1 is exactly the original app's shape, and adopting it records the version alone" do
    ref = fresh("workshop_test_migration_ref")
    run(ref, [{0, Workshop.UsersMigration} | Workshop.ReferenceMigrations.all()], :up)
    reference = shape(ref)

    lib = fresh("workshop_test_migration_lib")
    run(lib, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigration}], :up)
    library = shape(lib)

    assert library.columns == reference.columns
    assert library.indexes == reference.indexes
    assert library.constraints == reference.constraints

    # Over the original app's tables: up refuses them unchecked; adopt
    # checks them, makes nothing, changes nothing, and records the version.
    assert version(ref) == [[nil]]

    assert_raise Workshop.Migration.ShapeError, fn ->
      run(ref, [{6, Workshop.LibraryMigration}], :up)
    end

    assert version(ref) == [[nil]]
    run(ref, [{6, Workshop.AdoptMigration}], :up)
    assert version(ref) == [["1"]]
    assert shape(ref) == reference
  end

  defp owner_index(pid),
    do: q(pid, "SELECT indexname FROM pg_indexes WHERE indexname = 'users_one_workshop_owner'")

  defp user(pid, role) do
    q(
      pid,
      "INSERT INTO users (id, name, workshop_role) VALUES (gen_random_uuid(), 'u' || floor(random() * 1e9)::text, #{if role, do: "'#{role}'", else: "NULL"}) RETURNING 1"
    )
  end

  test "v2 is v1 without the one-owner index, fresh or over v1, and its down restores it" do
    ref = fresh("workshop_test_migration_v1")
    run(ref, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigration}], :up)
    v1 = shape(ref)
    assert owner_index(ref) == [["users_one_workshop_owner"]]

    # Fresh, straight to v2.
    fresh2 = fresh("workshop_test_migration_v2")
    run(fresh2, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV2}], :up)
    assert version(fresh2) == [["2"]]
    v2 = shape(fresh2)
    assert owner_index(fresh2) == []
    assert v2.columns == v1.columns
    assert v2.constraints == v1.constraints

    assert v2.indexes ==
             Enum.reject(v1.indexes, fn [_, name, _] -> name == "users_one_workshop_owner" end)

    # Over v1: the same shape, the version moved.
    run(ref, [{2, Workshop.LibraryMigrationV2}], :up)
    assert version(ref) == [["2"]]
    assert shape(ref) == v2

    # Two owners, then down to v1: refused, with a sentence, nothing changed.
    user(ref, "owner")
    user(ref, "owner")

    error =
      assert_raise RuntimeError, fn ->
        run(ref, [{2, Workshop.LibraryMigrationV2}], :down, to: 2)
      end

    assert error.message =~
             "The Workshop has 2 owners, and before version 2 it allows one at most"

    assert version(ref) == [["2"]]
    assert owner_index(ref) == []

    # One owner: down restores v1 exactly.
    q(ref, "UPDATE users SET workshop_role = 'member'")
    user(ref, "owner")
    run(ref, [{2, Workshop.LibraryMigrationV2}], :down, to: 2)
    assert version(ref) == [["1"]]
    assert shape(ref) == v1

    # Everything down from v2 with two owners: their roles would go, so it
    # is refused unless the caller says drop_data: true; then v1's down
    # takes the column, and there is no one-owner index to refuse.
    user(fresh2, "owner")
    user(fresh2, "owner")

    error =
      assert_raise Workshop.Migration.DataError, fn ->
        run(fresh2, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigration}], :down, to: 1)
      end

    assert error.message =~ "users.workshop_role: 2 rows would lose a value"
    assert version(fresh2) == [["2"]]

    run(fresh2, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationDropData}], :down,
      to: 1
    )

    assert q(
             fresh2,
             "SELECT tablename FROM pg_tables WHERE schemaname = 'public' AND tablename LIKE 'workshop_%'"
           ) == []
  end

  test "v3 adds asides, tags and reactions over v2, and its down takes exactly them away" do
    db = fresh("workshop_test_migration_v3")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV2}], :up)
    v2 = shape(db)

    v2_tables =
      q(db, "SELECT tablename FROM pg_tables WHERE tablename LIKE 'workshop_%' ORDER BY 1")

    run(db, [{2, Workshop.LibraryMigrationV3}], :up)
    assert version(db) == [["3"]]

    assert q(db, "SELECT tablename FROM pg_tables WHERE tablename LIKE 'workshop_%' ORDER BY 1") ==
             Enum.sort(v2_tables ++ [["workshop_reactions"], ["workshop_tags"]])

    assert [["aside", "boolean", "NO", "false"]] =
             q(db, """
             SELECT column_name, data_type, is_nullable, column_default FROM information_schema.columns
              WHERE table_name = 'workshop_messages' AND column_name = 'aside'
             """)

    assert q(
             db,
             "SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'workshop_reactions_pkey'"
           ) ==
             [["PRIMARY KEY (message_id, user_id, reaction)"]]

    # An aside is a person's text only.
    q(
      db,
      "INSERT INTO workshop_threads (title, last_message_at, inserted_at) VALUES ('t', now(), now())"
    )

    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_messages (thread_id, author_kind, kind, body, aside, inserted_at) " <>
          "SELECT id, 'agent', 'text', 'x', true, now() FROM workshop_threads"
      )
    end

    # Running it again is nothing; down to v2 is v2 exactly.
    run(db, [{2, Workshop.LibraryMigrationV3}], :up)
    run(db, [{2, Workshop.LibraryMigrationV3}], :down, to: 2)
    assert version(db) == [["2"]]
    assert shape(db) == v2
  end

  test "v4 adds whether a person named a thread over v3, and its down takes exactly it away" do
    db = fresh("workshop_test_migration_v4")

    run(
      db,
      [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV3}],
      :up
    )

    v3 = shape(db)
    run(db, [{2, Workshop.LibraryMigrationV4}], :up)
    assert version(db) == [["4"]]

    assert [["named", "boolean", "NO", "false"]] =
             q(db, """
             SELECT column_name, data_type, is_nullable, column_default FROM information_schema.columns
              WHERE table_name = 'workshop_threads' AND column_name = 'named'
             """)

    run(db, [{2, Workshop.LibraryMigrationV4}], :up)
    run(db, [{2, Workshop.LibraryMigrationV4}], :down, to: 2)
    assert version(db) == [["3"]]
    assert shape(db) == v3
  end

  test "v5 adds agents over v4 without rewriting a row, and its down takes exactly them away" do
    db = fresh("workshop_test_migration_v5")

    run(
      db,
      [
        {0, Workshop.UsersMigration},
        {1, Workshop.LibraryMigrationV2},
        {2, Workshop.LibraryMigrationV3},
        {3, Workshop.LibraryMigrationV4}
      ],
      :up
    )

    v4 = shape(db)

    # A v4 thread and agent message: read as the deployer's after v5.
    q(
      db,
      "INSERT INTO workshop_threads (title, last_message_at, inserted_at) VALUES ('t', now(), now())"
    )

    q(
      db,
      "INSERT INTO workshop_messages (thread_id, author_kind, kind, body, inserted_at) " <>
        "SELECT id, 'agent', 'text', 'old', now() FROM workshop_threads"
    )

    run(db, [{4, Workshop.LibraryMigrationV5}], :up)
    assert version(db) == [["5"]]
    assert q(db, "SELECT agent_id FROM workshop_threads") == [[nil]]
    assert q(db, "SELECT agent_id, handover_ref FROM workshop_messages") == [[nil, nil]]

    q(db, "INSERT INTO users (id, name) VALUES ('00000000-0000-0000-0000-00000000000b', 'bo')")

    insert_agent = fn hash ->
      q(
        db,
        "INSERT INTO workshop_agents (kind, user_id, token_hash, inserted_at) VALUES " <>
          "('builder', '00000000-0000-0000-0000-00000000000b', decode('#{hash}', 'hex'), now()) RETURNING id"
      )
    end

    [[agent_id]] = insert_agent.(String.duplicate("ab", 32))

    # One unrevoked agent a person; only builders are minted; the hash is a sha256.
    assert_raise Postgrex.Error, fn -> insert_agent.(String.duplicate("cd", 32)) end

    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_agents (kind, token_hash, inserted_at) " <>
          "VALUES ('deployer', decode('#{String.duplicate("ef", 32)}', 'hex'), now())"
      )
    end

    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_agents (kind, token_hash, inserted_at) VALUES ('builder', 'x', now())"
      )
    end

    msg = fn kind, extra ->
      q(
        db,
        "INSERT INTO workshop_messages (thread_id, author_kind, kind, body, agent_id, handover_ref, inserted_at) " <>
          "SELECT id, 'agent', '#{kind}', 'x', #{extra}, now() FROM workshop_threads"
      )
    end

    # A builder's text and handover; never a builder's card, never a
    # handover without its agent or its ref.
    msg.("text", "#{agent_id}, NULL")
    msg.("handover", "#{agent_id}, 'pr-1'")
    assert_raise Postgrex.Error, fn -> msg.("approval", "#{agent_id}, NULL") end
    assert_raise Postgrex.Error, fn -> msg.("handover", "NULL, 'pr-1'") end
    assert_raise Postgrex.Error, fn -> msg.("handover", "#{agent_id}, NULL") end
    assert_raise Postgrex.Error, fn -> msg.("text", "NULL, 'pr-1'") end

    # Running it again is nothing. Down over a builder and its messages is
    # refused; with drop_data: true, down to v4 is v4 exactly.
    run(db, [{4, Workshop.LibraryMigrationV5}], :up)

    assert_raise Workshop.Migration.DataError, fn ->
      run(db, [{4, Workshop.LibraryMigrationV5}], :down, to: 4)
    end

    assert version(db) == [["5"]]
    run(db, [{4, Workshop.LibraryMigrationV5DropData}], :down, to: 4)
    assert version(db) == [["4"]]
    assert shape(db) == v4

    assert q(db, "SELECT to_regclass('public.workshop_agents') IS NULL") == [[true]]
  end

  test "v6 adds when a reader saw the reactions over v5, and its down takes exactly it away" do
    db = fresh("workshop_test_migration_v6")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV5}], :up)
    v5 = shape(db)
    run(db, [{2, Workshop.LibraryMigrationV6}], :up)
    assert version(db) == [["6"]]

    assert [["reactions_seen_at", "NO"]] =
             q(db, """
             SELECT column_name, is_nullable FROM information_schema.columns
              WHERE table_name = 'workshop_reads' AND column_name = 'reactions_seen_at'
             """)

    run(db, [{2, Workshop.LibraryMigrationV6}], :up)
    run(db, [{2, Workshop.LibraryMigrationV6}], :down, to: 2)
    assert version(db) == [["5"]]
    assert shape(db) == v5
  end

  test "v7 adds my agent over v6 without rewriting a row, and its down takes exactly it away" do
    db = fresh("workshop_test_migration_v7")

    run(
      db,
      [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV6}],
      :up
    )

    v6 = shape(db)

    q(
      db,
      "INSERT INTO workshop_threads (title, last_message_at, inserted_at) VALUES ('t', now(), now())"
    )

    q(db, "INSERT INTO users (id, name) VALUES ('00000000-0000-0000-0000-00000000000c', 'cy')")

    q(
      db,
      "INSERT INTO workshop_messages (thread_id, author_kind, user_id, kind, body, inserted_at) " <>
        "SELECT id, 'user', '00000000-0000-0000-0000-00000000000c', 'text', 'old', now() FROM workshop_threads"
    )

    run(db, [{2, Workshop.LibraryMigrationV7}], :up)
    assert version(db) == [["7"]]
    # A message from before: not routed, so read by its thread's owner now.
    assert q(db, "SELECT routed, routed_agent_id, move_agent_id FROM workshop_messages") == [
             [false, nil, nil]
           ]

    move = fn extra ->
      q(
        db,
        "INSERT INTO workshop_messages (thread_id, author_kind, user_id, kind, body, move_agent_id, inserted_at) " <>
          "SELECT id, 'user', '00000000-0000-0000-0000-00000000000c', #{extra}, now() FROM workshop_threads"
      )
    end

    # A person's move; never an agent's, never a move target on a text.
    move.("'move', 'Moved', NULL")

    assert_raise Postgrex.Error, fn -> move.("'text', 'x', 5") end

    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_messages (thread_id, author_kind, kind, body, inserted_at) " <>
          "SELECT id, 'agent', 'move', 'x', now() FROM workshop_threads"
      )
    end

    # One open request a person; a known route only.
    req = fn ->
      q(
        db,
        "INSERT INTO workshop_agent_requests (user_id, state, inserted_at) " <>
          "VALUES ('00000000-0000-0000-0000-00000000000c', 'pending', now())"
      )
    end

    req.()
    assert_raise Postgrex.Error, req

    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_agent_prefs (user_id, route, updated_at) " <>
          "VALUES ('00000000-0000-0000-0000-00000000000c', 'theirs', now())"
      )
    end

    run(db, [{2, Workshop.LibraryMigrationV7}], :up)

    assert_raise Workshop.Migration.DataError, fn ->
      run(db, [{2, Workshop.LibraryMigrationV7}], :down, to: 2)
    end

    assert version(db) == [["7"]]
    run(db, [{2, Workshop.LibraryMigrationV7DropData}], :down, to: 2)
    assert version(db) == [["6"]]
    assert shape(db) == v6
    assert q(db, "SELECT count(*) FROM workshop_messages") == [[1]]
  end

  test "v8 adds personal pins over v7, and its down takes exactly them away" do
    db = fresh("workshop_test_migration_v8")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV7}], :up)
    v7 = shape(db)
    run(db, [{2, Workshop.LibraryMigrationV8}], :up)
    assert version(db) == [["8"]]

    assert q(
             db,
             "SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'workshop_pins_pkey'"
           ) == [["PRIMARY KEY (user_id, thread_id)"]]

    run(db, [{2, Workshop.LibraryMigrationV8}], :up)
    run(db, [{2, Workshop.LibraryMigrationV8}], :down, to: 2)
    assert version(db) == [["7"]]
    assert shape(db) == v7
    assert q(db, "SELECT to_regclass('public.workshop_pins') IS NULL") == [[true]]
  end

  test "v9 adds an owner's Telegram over v8, and its down takes exactly it away" do
    db = fresh("workshop_test_migration_v9")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV8}], :up)
    v8 = shape(db)
    run(db, [{2, Workshop.LibraryMigrationV9}], :up)
    assert version(db) == [["9"]]

    assert q(
             db,
             "SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'workshop_telegram_user_id_fkey'"
           ) == [["FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE"]]

    # Every column but the key and the token is nullable or defaulted:
    # code that does not know the table writes nothing to it.
    assert q(
             db,
             "SELECT column_name FROM information_schema.columns WHERE table_name = 'workshop_telegram' " <>
               "AND is_nullable = 'NO' AND column_default IS NULL ORDER BY 1"
           ) == [["bot_username"], ["token_box"], ["updated_at"], ["user_id"]]

    run(db, [{2, Workshop.LibraryMigrationV9}], :up)
    run(db, [{2, Workshop.LibraryMigrationV9}], :down, to: 2)
    assert version(db) == [["8"]]
    assert shape(db) == v8
    assert q(db, "SELECT to_regclass('public.workshop_telegram') IS NULL") == [[true]]
  end

  test "v10 adds the knowledge base over v9 without rewriting a row, and its down takes exactly it away" do
    db = fresh("workshop_test_migration_v10")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV9}], :up)
    v9 = shape(db)

    q(
      db,
      "INSERT INTO workshop_threads (title, last_message_at, inserted_at) VALUES ('t', now(), now())"
    )

    q(db, "INSERT INTO users (id, name) VALUES ('00000000-0000-0000-0000-00000000000d', 'di')")

    # A v9 line: unchanged by v10.
    q(
      db,
      "INSERT INTO workshop_messages (thread_id, author_kind, user_id, kind, body, inserted_at) " <>
        "SELECT id, 'user', '00000000-0000-0000-0000-00000000000d', 'text', 'old', now() FROM workshop_threads"
    )

    run(db, [{2, Workshop.LibraryMigrationV10}], :up)
    assert version(db) == [["10"]]
    assert q(db, "SELECT truth_id FROM workshop_messages") == [[nil]]
    assert q(db, "SELECT truth_id FROM workshop_threads") == [[nil]]

    # Old code's writes still land: a message and a thread with v9's columns.
    q(
      db,
      "INSERT INTO workshop_messages (thread_id, author_kind, kind, body, inserted_at) " <>
        "SELECT id, 'agent', 'text', 'v9 code', now() FROM workshop_threads"
    )

    truth = fn extra ->
      q(
        db,
        "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at#{elem(extra, 0)}) " <>
          "VALUES ('The gate runs every suite.', 'Use this before saying a change passes.', " <>
          "#{elem(extra, 1)}, now(), 'deployer', now()#{elem(extra, 2)}) RETURNING id"
      )
    end

    [[t1]] = truth.({"", "'active'", ""})

    # The searchable column is made by Postgres from the words.
    assert [[true]] =
             q(
               db,
               "SELECT search @@ websearch_to_tsquery('english', 'suites') FROM workshop_truths WHERE id = #{t1}"
             )

    # States are four; an ended truth has its end, a live one none; a
    # retired one its reason and nothing else does.
    assert_raise Postgrex.Error, fn -> truth.({"", "'wrong'", ""}) end
    assert_raise Postgrex.Error, fn -> truth.({", valid_until", "'active'", ", now()"}) end
    assert_raise Postgrex.Error, fn -> truth.({"", "'retired'", ""}) end

    assert_raise Postgrex.Error, fn ->
      truth.({", valid_until", "'retired'", ", now()"})
    end

    [[_]] = truth.({", valid_until, retired_reason", "'retired'", ", now(), 'gone'"})

    # One line of at most 200 characters.
    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at) " <>
          "VALUES (E'two\\nlines', 'u', 'active', now(), 'deployer', now())"
      )
    end

    # A truth is replaced once.
    replace = fn ->
      q(
        db,
        "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at, replaces_id) " <>
          "VALUES ('n', 'u', 'active', now(), 'deployer', now(), #{t1})"
      )
    end

    replace.()
    assert_raise Postgrex.Error, replace

    # Tags are lowercase labels; a link never points at itself; one open
    # dispute a truth.
    assert_raise Postgrex.Error, fn ->
      q(db, "INSERT INTO workshop_truth_tags (truth_id, tag) VALUES (#{t1}, 'UI')")
    end

    q(db, "INSERT INTO workshop_truth_tags (truth_id, tag) VALUES (#{t1}, 'area:ui-2')")

    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_truth_links (from_id, to_id, note, inserted_at) VALUES (#{t1}, #{t1}, 'x', now())"
      )
    end

    dispute = fn ->
      q(
        db,
        "INSERT INTO workshop_truth_disputes (truth_id, opened_kind, state, inserted_at) VALUES (#{t1}, 'user', 'open', now())"
      )
    end

    dispute.()
    assert_raise Postgrex.Error, dispute

    # A builder's row is always a flag, and only a builder's is.
    row = fn kind, state ->
      q(
        db,
        "INSERT INTO workshop_truth_disputes (truth_id, opened_kind, state, inserted_at) " <>
          "VALUES (#{t1}, '#{kind}', '#{state}', now())"
      )
    end

    row.("builder", "dismissed")
    assert_raise Postgrex.Error, fn -> row.("user", "dismissed") end
    assert_raise Postgrex.Error, fn -> row.("user", "flagged") end

    # An event says who did it: a person, the deployer or a builder.
    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_truth_events (kind, truth_id, actor_kind, inserted_at) " <>
          "VALUES ('disputed', #{t1}, 'stranger', now())"
      )
    end

    q(
      db,
      "INSERT INTO workshop_truth_events (kind, truth_id, actor_kind, inserted_at) " <>
        "VALUES ('disputed', #{t1}, 'deployer', now())"
    )

    # A truth line is an agent's and names its truth; a dispute line either
    # author's; truth_id on any other line is refused.
    line = fn author, user, kind, truth_id ->
      q(
        db,
        "INSERT INTO workshop_messages (thread_id, author_kind, user_id, kind, body, truth_id, inserted_at) " <>
          "SELECT id, '#{author}', #{user}, '#{kind}', 'x', #{truth_id}, now() FROM workshop_threads"
      )
    end

    person = "'00000000-0000-0000-0000-00000000000d'"
    line.("agent", "NULL", "truth", t1)
    line.("agent", "NULL", "dispute", t1)
    line.("user", person, "dispute", t1)
    assert_raise Postgrex.Error, fn -> line.("user", person, "truth", t1) end
    assert_raise Postgrex.Error, fn -> line.("agent", "NULL", "truth", "NULL") end
    assert_raise Postgrex.Error, fn -> line.("agent", "NULL", "text", t1) end

    # Running it again is nothing. Down over truths is refused; with
    # drop_data: true, down to v9 is v9 exactly, and the v9 lines stay.
    run(db, [{2, Workshop.LibraryMigrationV10}], :up)

    error =
      assert_raise Workshop.Migration.DataError, fn ->
        run(db, [{2, Workshop.LibraryMigrationV10}], :down, to: 2)
      end

    assert error.message =~ "workshop_truths: 3 rows"
    assert version(db) == [["10"]]
    run(db, [{2, Workshop.LibraryMigrationV10DropData}], :down, to: 2)
    assert version(db) == [["9"]]
    assert shape(db) == v9
    assert q(db, "SELECT count(*) FROM workshop_messages") == [[2]]
    assert q(db, "SELECT to_regclass('public.workshop_truths') IS NULL") == [[true]]
  end

  test "v11 lets a release name a 64-hex commit over v10, and its down takes exactly that away" do
    db = fresh("workshop_test_migration_v11")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV10}], :up)
    v10 = shape(db)

    release = fn version, sha ->
      q(
        db,
        "INSERT INTO workshop_releases (version, number, sha, body, shipped_at, inserted_at, updated_at) " <>
          "VALUES ('#{version}', #{String.trim_leading(version, "v")}, '#{sha}', 'x', now(), now(), now())"
      )
    end

    sha1 = String.duplicate("a1", 20)
    sha256 = String.duplicate("c3", 32)

    # v10 holds a 40-hex release, and refuses a 64-hex one.
    release.("v1", sha1)
    assert_raise Postgrex.Error, fn -> release.("v2", sha256) end

    run(db, [{2, Workshop.LibraryMigrationV11}], :up)
    assert version(db) == [["11"]]
    assert q(db, "SELECT sha FROM workshop_releases") == [[sha1]]

    # Only the check changed: v10's shape with the one definition widened.
    after_v11 = shape(db)
    assert after_v11.columns == v10.columns
    assert after_v11.indexes == v10.indexes

    assert Enum.reject(after_v11.constraints, &(Enum.at(&1, 1) == "workshop_releases_sha")) ==
             Enum.reject(v10.constraints, &(Enum.at(&1, 1) == "workshop_releases_sha"))

    assert [["workshop_releases", "workshop_releases_sha", widened]] =
             Enum.filter(after_v11.constraints, &(Enum.at(&1, 1) == "workshop_releases_sha"))

    assert widened =~ "{64}"

    # 40 and 64 lowercase hex (old code's 40-hex writes still land); nothing
    # between, over, uppercase or non-hex.
    release.("v4", String.duplicate("b2", 20))
    q(db, "DELETE FROM workshop_releases WHERE version = 'v4'")
    release.("v2", sha256)
    assert_raise Postgrex.Error, fn -> release.("v3", String.slice(sha256, 0, 63)) end
    assert_raise Postgrex.Error, fn -> release.("v3", sha256 <> "c") end
    assert_raise Postgrex.Error, fn -> release.("v3", String.upcase(sha256)) end
    assert_raise Postgrex.Error, fn -> release.("v3", String.duplicate("g", 64)) end
    assert_raise Postgrex.Error, fn -> release.("v3", String.slice(sha256, 0, 50)) end

    # Running it again is nothing. Down over a 64-hex release is refused;
    # with drop_data: true it deletes that release alone and is v10 exactly.
    run(db, [{2, Workshop.LibraryMigrationV11}], :up)

    error =
      assert_raise Workshop.Migration.DataError, fn ->
        run(db, [{2, Workshop.LibraryMigrationV11}], :down, to: 2)
      end

    assert error.message =~ "workshop_releases.sha: 1 row would lose a value"
    assert version(db) == [["11"]]

    run(db, [{2, Workshop.LibraryMigrationV11DropData}], :down, to: 2)
    assert version(db) == [["10"]]
    assert shape(db) == v10
    assert q(db, "SELECT sha FROM workshop_releases") == [[sha1]]

    # With only 40-hex releases, down goes through with nothing to lose.
    run(db, [{2, Workshop.LibraryMigrationV11}], :up)
    run(db, [{2, Workshop.LibraryMigrationV11}], :down, to: 2)
    assert version(db) == [["10"]]
    assert shape(db) == v10
  end

  test "v12 adds the docs tables alone; the orientation cannot be deleted; down refuses people's docs" do
    db = fresh("workshop_test_migration_v12")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV11}], :up)
    v11 = shape(db)
    q(db, "INSERT INTO users (id, name) VALUES ('00000000-0000-0000-0000-0000000000d1', 'di')")

    run(db, [{2, Workshop.LibraryMigrationV12}], :up)
    assert version(db) == [["12"]]

    assert Enum.reject(shape(db).columns, &(hd(&1) in ["workshop_docs", "workshop_doc_tags"])) ==
             v11.columns

    doc = fn slug, extra ->
      q(
        db,
        "INSERT INTO workshop_docs (base_id, version, slug, title, body, why, actor_kind, actor_user, inserted_at#{extra.cols}) " <>
          "VALUES (currval('workshop_docs_id_seq'::regclass), 1, '#{slug}', 'T', 'b', 'w', 'user', " <>
          "'00000000-0000-0000-0000-0000000000d1', now()#{extra.vals}) RETURNING id"
      )
    end

    # base_id points at its own id (currval after nextval in the same row).
    q(db, "SELECT nextval('workshop_docs_id_seq'::regclass)")
    doc.("orientation", %{cols: ", orientation", vals: ", true"})

    # The orientation may never be deleted, and there is one.
    assert_raise Postgrex.Error, fn ->
      q(db, "UPDATE workshop_docs SET deleted_at = now() WHERE orientation")
    end

    q(db, "SELECT nextval('workshop_docs_id_seq'::regclass)")

    assert_raise Postgrex.Error, fn ->
      doc.("second", %{cols: ", orientation", vals: ", true"})
    end

    # The checks: a slug's shape, a why on every version, the actor kinds.
    q(db, "SELECT nextval('workshop_docs_id_seq'::regclass)")
    assert_raise Postgrex.Error, fn -> doc.("Bad Slug", %{cols: "", vals: ""}) end

    assert_raise Postgrex.Error, fn ->
      doc.("ok", %{cols: ", tags", vals: ", array_fill('t'::text, ARRAY[17])"})
    end

    q(
      db,
      "INSERT INTO workshop_doc_tags (slug, description, color, inserted_at, updated_at) VALUES ('area:ops', 'd', 'blue', now(), now())"
    )

    assert_raise Postgrex.Error, fn ->
      q(
        db,
        "INSERT INTO workshop_doc_tags (slug, description, color, inserted_at, updated_at) VALUES ('Area', 'd', 'blue', now(), now())"
      )
    end

    # A person's row or a tag is a loss: down refuses, drop_data takes them.
    error =
      assert_raise Workshop.Migration.DataError, fn ->
        run(db, [{2, Workshop.LibraryMigrationV12}], :down, to: 2)
      end

    assert error.message =~ "workshop_doc"
    run(db, [{2, Workshop.LibraryMigrationV12DropData}], :down, to: 2)
    assert version(db) == [["11"]]
    assert shape(db) == v11
    assert q(db, "SELECT count(*) FROM users") == [[1]]
  end

  test "v13 adds the saved queries' table alone; its checks hold; down refuses a saved query" do
    db = fresh("workshop_test_migration_v13")
    run(db, [{0, Workshop.UsersMigration}, {1, Workshop.LibraryMigrationV12DropData}], :up)
    v12 = shape(db)

    run(db, [{2, Workshop.LibraryMigrationV13}], :up)
    assert version(db) == [["13"]]
    assert Enum.reject(shape(db).columns, &(hd(&1) == "workshop_queries")) == v12.columns

    insert = fn name, desc ->
      q(
        db,
        "INSERT INTO workshop_queries (base_id, version, name, description, sql, why, actor_kind, inserted_at) " <>
          "VALUES (1, 1, '#{name}', '#{desc}', 'SELECT 1', 'w', 'deployer', now())"
      )
    end

    assert_raise Postgrex.Error, fn -> insert.("Bad", "d") end
    assert_raise Postgrex.Error, fn -> insert.("1x", "d") end
    assert_raise Postgrex.Error, fn -> insert.("ok", "a\tb") end
    insert.("ok", "d")

    error =
      assert_raise Workshop.Migration.DataError, fn ->
        run(db, [{2, Workshop.LibraryMigrationV13}], :down, to: 2)
      end

    assert error.message =~ "workshop_queries"
  end

  test "v14 adds the saved views' table alone; its checks hold; down refuses a saved view" do
    db = fresh("workshop_test_migration_v14")

    run(
      db,
      [
        {0, Workshop.UsersMigration},
        {1, Workshop.LibraryMigrationV12DropData},
        {2, Workshop.LibraryMigrationV13}
      ],
      :up
    )

    v13 = shape(db)
    run(db, [{3, Workshop.LibraryMigrationV14}], :up)
    assert version(db) == [["14"]]
    assert Enum.reject(shape(db).columns, &(hd(&1) == "workshop_doc_views")) == v13.columns

    insert = fn slug, name, extra ->
      q(
        db,
        "INSERT INTO workshop_doc_views (slug, name, tags, sort, layout, group_by, edited_days, updated_kind, inserted_at, updated_at) " <>
          "VALUES ('#{slug}', '#{name}', '{}', 'recent', #{extra}, 'deployer', now(), now())"
      )
    end

    # A slug, a plain name, a known sort and layout, a board that groups, a window of 1 to 365 days.
    assert_raise Postgrex.Error, fn -> insert.("Bad", "n", "'list', NULL, NULL") end
    assert_raise Postgrex.Error, fn -> insert.("ok", "a\tb", "'list', NULL, NULL") end
    assert_raise Postgrex.Error, fn -> insert.("ok", "n", "'grid', NULL, NULL") end
    assert_raise Postgrex.Error, fn -> insert.("ok", "n", "'list', NULL, 0") end
    insert.("ok", "n", "'board', 'status', 7")
    assert_raise Postgrex.Error, fn -> insert.("ok", "n", "'list', NULL, NULL") end

    error =
      assert_raise Workshop.Migration.DataError, fn ->
        run(db, [{3, Workshop.LibraryMigrationV14}], :down, to: 3)
      end

    assert error.message =~ "workshop_doc_views"

    # A tag's position: none, or 0 to 999.
    tag = fn position ->
      q(
        db,
        "INSERT INTO workshop_doc_tags (slug, description, color, position, inserted_at, updated_at) " <>
          "VALUES ('t#{position}', 'd', 'grey', #{position}, now(), now())"
      )
    end

    assert_raise Postgrex.Error, fn -> tag.(1000) end
    assert_raise Postgrex.Error, fn -> tag.(-1) end
    tag.(0)
    tag.(999)
  end
end
