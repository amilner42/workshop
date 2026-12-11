defmodule Workshop.QueriesRunnerTest do
  @moduledoc """
  How a saved query runs (docs/workshop.md, "Queries", How a query runs),
  against a real Postgres outside the sandbox (`Workshop.QueryTestRepo`,
  a 1 s statement timeout): a read-only transaction that is always rolled
  back; one statement; writes, locks, sequences, `COPY` and a second
  statement refused; session state and advisory locks never outlive the
  run; rows and the result's size capped; every value as text JSON can
  carry. And the node's runs (`Workshop.Queries.Runs`): cached, single
  flight, a cap on runs at once, a hard stop.
  """
  use ExUnit.Case, async: false

  # Runs as the plain role ws_query_test (test_helper.exs).
  @moduletag :pg_query_role

  alias Workshop.Queries.{Runner, Runs}
  # The administrator: the probe table, grants, the catalog's view.
  alias Workshop.QueryAdminRepo, as: R

  setup_all do
    R.query!("DROP TABLE IF EXISTS ws_runner_probe", [])
    R.query!("CREATE TABLE ws_runner_probe (id serial PRIMARY KEY, word text)", [])
    R.query!("INSERT INTO ws_runner_probe (word) VALUES ('one'), ('two')", [])
    # Every right but the read-only transaction's: what stops a write is the run.
    R.query!(
      "GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ws_runner_probe TO ws_query_test",
      []
    )

    R.query!("GRANT USAGE ON SEQUENCE ws_runner_probe_id_seq TO ws_query_test", [])
    on_exit(fn -> R.query!("DROP TABLE IF EXISTS ws_runner_probe", []) end)
    :ok
  end

  setup do
    Runs.clear()
    Workshop.Queries.Guard.forget(Workshop.QueryTestRepo)
    :ok
  end

  defp words, do: R.query!("SELECT word FROM ws_runner_probe ORDER BY id", []).rows

  test "a query answers its columns and rows" do
    assert {:ok, %{columns: ["id", "word"], rows: [[1, "one"], [2, "two"]], truncated: false}} =
             Runner.run("SELECT id, word FROM ws_runner_probe ORDER BY id")

    # A trailing comment and a trailing semicolon are fine.
    assert {:ok, %{rows: [[1]]}} = Runner.run("SELECT 1 AS n -- the end\n;")
    assert {:ok, %{rows: [[3]]}} = Runner.run("WITH x AS (SELECT 3 AS n) SELECT n FROM x")
  end

  test "writes, DDL, COPY and a second statement are refused before they run" do
    for sql <- [
          "INSERT INTO ws_runner_probe (word) VALUES ('three')",
          "UPDATE ws_runner_probe SET word = 'x'",
          "DELETE FROM ws_runner_probe",
          "DROP TABLE ws_runner_probe",
          "CREATE TABLE ws_runner_new (id int)",
          "TRUNCATE ws_runner_probe",
          "COPY ws_runner_probe TO STDOUT",
          "SELECT 1; DELETE FROM ws_runner_probe",
          "SELECT 1) AS q; DELETE FROM ws_runner_probe; SELECT (1",
          "WITH gone AS (DELETE FROM ws_runner_probe RETURNING *) SELECT * FROM gone",
          "SELECT * FROM ws_runner_probe FOR UPDATE",
          "SELECT nextval('ws_runner_probe_id_seq')"
        ] do
      assert {:error, sentence} = Runner.run(sql), sql
      refute sentence =~ "Postgrex", sql
      assert words() == [["one"], ["two"]], sql
    end

    assert R.query!("SELECT to_regclass('ws_runner_new')", []).rows == [[nil]]
    assert R.query!("SELECT last_value FROM ws_runner_probe_id_seq", []).rows == [[2]]
  end

  test "a read-only transaction: a write hidden in a function is refused too" do
    R.query!(
      "CREATE OR REPLACE FUNCTION ws_runner_write() RETURNS int LANGUAGE sql AS " <>
        "$$ INSERT INTO ws_runner_probe (word) VALUES ('sneaky') RETURNING id $$",
      []
    )

    assert {:error, sentence} = Runner.run("SELECT ws_runner_write()")
    assert sentence =~ "read-only transaction"
    assert words() == [["one"], ["two"]]
  after
    R.query!("DROP FUNCTION IF EXISTS ws_runner_write()", [])
  end

  test "a query past the statement timeout is stopped, and the connection is fine after" do
    started = System.monotonic_time(:millisecond)

    assert {:error, "The query ran past 1000 ms and was stopped."} =
             Runner.run("SELECT pg_sleep(5)")

    assert System.monotonic_time(:millisecond) - started < 3_000
    assert {:ok, %{rows: [[1]]}} = Runner.run("SELECT 1")
  end

  test "session settings and advisory locks never outlive the run" do
    for _ <- 1..8 do
      assert {:ok, _} = Runner.run("SELECT set_config('application_name', 'ws-pwned', false)")
      assert {:ok, _} = Runner.run("SELECT pg_advisory_lock(424242)")
      assert {:ok, _} = Runner.run("SELECT pg_notify('ws_runner', 'hello')")
    end

    assert R.query!(
             "SELECT count(*) FROM pg_stat_activity WHERE application_name = 'ws-pwned'",
             []
           ).rows ==
             [[0]]

    assert R.query!(
             "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND objid = 424242",
             []
           ).rows == [[0]]
  end

  test "at most 1,000 rows, said when cut; a result over 1 MB is refused" do
    assert {:ok, %{rows: rows, truncated: true}} =
             Runner.run("SELECT g FROM generate_series(1, 5000) g")

    assert length(rows) == 1_000
    assert {:ok, %{truncated: false}} = Runner.run("SELECT g FROM generate_series(1, 1000) g")

    # A result past 1 MB: the database sends what fits, and says it was cut.
    assert {:ok, %{rows: rows, truncated: true}} =
             Runner.run("SELECT repeat('x', 3000) FROM generate_series(1, 1000)")

    assert length(rows) in 300..340
  end

  test "every value as JSON can carry it" do
    assert {:ok, %{rows: [row]}} =
             Runner.run("""
             SELECT 1 AS i, 9007199254740993::bigint AS big, 1.5::float8 AS f, 12.340::numeric AS dec,
                    'NaN'::float8 AS nan, NULL AS nothing, true AS yes, '2026-12-10'::date AS day,
                    '2026-12-10 10:00:00'::timestamp AS at, '{"a": [1, 2]}'::jsonb AS doc,
                    ARRAY[1, 2] AS arr, '\\xdeadbeef'::bytea AS bytes,
                    '00000000-0000-0000-0000-0000000000ab'::uuid AS id, repeat('y', 2500) AS long
             """)

    [i, big, f, dec, nan, nothing, yes, day, at, doc, arr, bytes, id, long] = row

    assert {i, big, f, dec, nothing, yes, day, at} ==
             {1, "9007199254740993", 1.5, "12.340", nil, true, "2026-12-10",
              "2026-12-10T10:00:00"}

    assert is_binary(nan)
    assert doc == ~s({"a":[1,2]})
    assert arr == "[1,2]"
    assert nan == "NaN"
    assert bytes == "\\xdeadbeef"
    assert id == "00000000-0000-0000-0000-0000000000ab"
    assert String.length(long) == 2_001 and String.ends_with?(long, "…")
    assert Jason.encode!(row)
  end

  test "an error is the database's own words, where in the query, nothing about the connection" do
    assert {:error, sentence} = Runner.run("SELECT * FROM nope")
    assert sentence == ~s[relation "nope" does not exist (at character 15)]
    refute sentence =~ ~r/localhost|password|postgres:\/\/|Postgrex|DBConnection/
  end

  # ---------- The node's runs ----------

  defp counting(
         answer \\ {:ok, %{columns: ["n"], rows: [[1]], truncated: false, ms: 1}},
         wait \\ 0
       ) do
    me = self()

    fn sql ->
      send(me, {:ran, sql})
      Process.sleep(wait)
      answer
    end
  end

  test "a result is cached per query version; a fresh run skips the cache" do
    run = counting()
    assert {:ok, _, at} = Runs.run({1, 1}, "q", false, "test", run)
    assert {:ok, _, ^at} = Runs.run({1, 1}, "q", false, "test", run)
    assert_received {:ran, "q"}
    refute_received {:ran, "q"}

    # Another version is another key.
    assert {:ok, _, _} = Runs.run({1, 2}, "q2", false, "test", run)
    assert_received {:ran, "q2"}

    assert {:ok, _, _} = Runs.run({1, 1}, "q", true, "test", run)
    assert_received {:ran, "q"}
  end

  test "an error is cached too (briefly)" do
    run = counting({:error, "boom"})
    assert {:error, "boom", _} = Runs.run({2, 1}, "bad", false, "test", run)
    assert {:error, "boom", _} = Runs.run({2, 1}, "bad", false, "test", run)
    assert_received {:ran, "bad"}
    refute_received {:ran, "bad"}
  end

  test "single flight: asked twice while running, it runs once and answers both" do
    run = counting({:ok, %{columns: [], rows: [], truncated: false, ms: 1}}, 300)
    tasks = for _ <- 1..5, do: Task.async(fn -> Runs.run({3, 1}, "slow", false, "test", run) end)
    answers = Enum.map(tasks, &Task.await/1)
    assert Enum.uniq(answers) |> length() == 1
    assert_received {:ran, "slow"}
    refute_received {:ran, "slow"}
  end

  test "at most two runs at once on the node: a third is busy at once, never queued" do
    run = counting({:ok, %{columns: [], rows: [], truncated: false, ms: 1}}, 500)
    a = Task.async(fn -> Runs.run({4, 1}, "a", false, "test", run) end)
    b = Task.async(fn -> Runs.run({5, 1}, "b", false, "test", run) end)
    assert_receive {:ran, "a"}, 1_000
    assert_receive {:ran, "b"}, 1_000
    assert Runs.run({6, 1}, "c", false, "test", run) == :busy
    assert {:ok, _, _} = Task.await(a)
    assert {:ok, _, _} = Task.await(b)
    assert Runs.running() == 0
    assert {:ok, _, _} = Runs.run({6, 1}, "c", false, "test", counting())
  end

  @tag :slow
  test "a run that does not answer is killed 2 s past its timeout, and its slot comes back" do
    run = counting({:ok, %{columns: [], rows: [], truncated: false, ms: 1}}, 10_000)
    started = System.monotonic_time(:millisecond)

    assert {:error, "The query ran past 1000 ms and was stopped.", _} =
             Runs.run({7, 1}, "stuck", false, "test", run)

    took = System.monotonic_time(:millisecond) - started
    assert took >= 3_000 and took < 4_500
    assert Runs.running() == 0
  end

  test "the host's settings: query_repo names the repo runs use; timeout and concurrency are bounded" do
    assert Workshop.Queries.repo() == Workshop.QueryTestRepo
    # Every run in this file went through it: the sandboxed repo could not
    # have opened a read-only transaction of its own.
    on_exit(fn ->
      Application.put_env(:workshop, :query_repo, Workshop.QueryTestRepo)
      Application.put_env(:workshop, :query_timeout_ms, 1_000)
      Application.delete_env(:workshop, :query_concurrency)
    end)

    Application.delete_env(:workshop, :query_repo)
    assert Workshop.Queries.repo() == Workshop.TestRepo

    for {set, want} <- [{60_000, 5_000}, {10, 100}, {2_500, 2_500}, {"x", 5_000}] do
      Application.put_env(:workshop, :query_timeout_ms, set)
      assert Workshop.Queries.timeout_ms() == want
    end

    for {set, want} <- [{10, 4}, {0, 1}, {3, 3}] do
      Application.put_env(:workshop, :query_concurrency, set)
      assert Workshop.Queries.concurrency() == want
    end
  end

  # ---------- The review's cases ----------

  # The highest total memory of the node while `fun` runs, past what it
  # was when it began, in MB.
  defp peak_mb(fun) do
    :erlang.garbage_collect()
    base = :erlang.memory(:total)
    me = self()

    sampler =
      spawn(fn ->
        loop = fn loop, top ->
          receive do
            :stop -> send(me, {:peak, top})
          after
            2 -> loop.(loop, max(top, :erlang.memory(:total)))
          end
        end

        loop.(loop, base)
      end)

    result = fun.()
    send(sampler, :stop)
    assert_receive {:peak, top}, 5_000
    {result, (top - base) / 1_048_576}
  end

  test "the database counts the bytes: a result past 1 MB is cut there, and the app's memory stays small" do
    for sql <- [
          "SELECT repeat('x', 5000000) AS big FROM generate_series(1, 8)",
          "SELECT repeat('x', 100000000) FROM generate_series(1, 8)",
          "SELECT array_agg(g) FROM generate_series(1, 20000000) g"
        ] do
      {result, mb} = peak_mb(fn -> Runner.run(sql) end)

      IO.puts(
        "    #{String.slice(sql, 0, 60)}: #{Float.round(mb, 1)} MB at most, #{inspect(elem(result, 0))}"
      )

      assert mb < 40, "#{sql}: #{mb} MB"

      case result do
        {:ok, %{rows: rows, truncated: true}} ->
          assert byte_size(Jason.encode!(rows)) <= 1_100_000

        {:error, _} ->
          :ok
      end
    end

    # Under the cap, every row; the first row past it is never sent.
    assert {:ok, %{rows: rows, truncated: true}} =
             Runner.run("SELECT repeat('y', 300000) AS t FROM generate_series(1, 10)")

    assert length(rows) == 3
  end

  test "names and shapes as the query gives them: duplicates, none, composites, arrays, json, bytes, nulls" do
    assert {:ok, %{columns: ["a", "a"], rows: [[1, 2]]}} = Runner.run("SELECT 1 AS a, 2 AS a")
    assert {:ok, %{columns: [], rows: [[]]}} = Runner.run("SELECT")
    assert {:ok, %{rows: [[r]]}} = Runner.run("SELECT ROW(1, 'x') AS r")
    assert r == ~s({"f1":1,"f2":"x"})

    assert {:ok, %{rows: [[j]]}} =
             Runner.run(~s(SELECT '{"a": 1.5, "b": [2.50, 1e3]}'::jsonb AS j))

    assert j == ~s({"a":1.5,"b":[2.50,1000]})

    assert {:ok, %{rows: [[nil, "{}", "\\x00ff"]]}} =
             Runner.run("SELECT NULL AS n, '{}'::json AS j, '\\x00ff'::bytea AS b")

    # A type the driver could not read comes as its JSON text, never a lost connection.
    assert {:ok, %{rows: [["<a>1</a>"]]}} = Runner.run("SELECT '<a>1</a>'::xml AS doc")
    assert {:ok, %{columns: [], rows: []}} = Runner.run("SELECT 1 WHERE false")
  end

  @tag :pg_superuser
  test "a superuser's connection: queries are off, with the reason, and nothing runs" do
    on_exit(fn ->
      Application.put_env(:workshop, :query_repo, Workshop.QueryTestRepo)
      Workshop.Queries.Guard.forget(Workshop.QueryAdminRepo)
    end)

    Application.put_env(:workshop, :query_repo, Workshop.QueryAdminRepo)

    assert {:off,
            "Queries are off: this app connects to its database as a superuser. See docs/host.md, Fencing queries."} =
             Runner.run("SELECT pg_read_file('postgresql.conf')")
  end

  @tag :pg_superuser
  test "a role that may end others' sessions or read server files: off too; plain: on, with the log warning" do
    assert {:ok, [warning]} =
             Workshop.Queries.Guard.check(Workshop.QueryTestRepo, &Workshop.QueryTestRepo.query/2)

    assert warning =~ "pg_logical_emit_message"

    for role <- ~w(pg_signal_backend pg_read_server_files pg_monitor) do
      R.query!("GRANT #{role} TO ws_query_test", [])
      Workshop.Queries.Guard.forget(Workshop.QueryTestRepo)

      try do
        assert {:off, sentence} = Runner.run("SELECT 1")
        assert sentence =~ "is or can become #{role}"
      after
        R.query!("REVOKE #{role} FROM ws_query_test", [])
        Workshop.Queries.Guard.forget(Workshop.QueryTestRepo)
      end
    end

    assert {:ok, %{rows: [[1]]}} = Runner.run("SELECT 1 AS n")
  end

  @tag :pg_superuser
  @tag :pg_extensions
  test "dblink or a foreign server the role may use: off; pg_logical_emit_message revoked: no warning" do
    guard = fn ->
      Workshop.Queries.Guard.forget(Workshop.QueryTestRepo)
      Workshop.Queries.Guard.check(Workshop.QueryTestRepo, &Workshop.QueryTestRepo.query/2)
    end

    R.query!("CREATE EXTENSION IF NOT EXISTS dblink", [])

    try do
      assert {:off, sentence} = guard.()
      assert sentence =~ "can use dblink"
    after
      R.query!("DROP EXTENSION dblink", [])
    end

    R.query!("CREATE EXTENSION IF NOT EXISTS postgres_fdw", [])

    R.query!(
      "CREATE SERVER ws_elsewhere FOREIGN DATA WRAPPER postgres_fdw OPTIONS (host '127.0.0.1')",
      []
    )

    R.query!("GRANT USAGE ON FOREIGN SERVER ws_elsewhere TO ws_query_test", [])

    try do
      assert {:off, sentence} = guard.()
      assert sentence =~ "foreign server"
    after
      R.query!("DROP EXTENSION postgres_fdw CASCADE", [])
    end

    sigs =
      R.query!(
        "SELECT oid::regprocedure::text FROM pg_proc WHERE proname = 'pg_logical_emit_message'",
        []
      ).rows

    for [sig] <- sigs, do: R.query!("REVOKE EXECUTE ON FUNCTION #{sig} FROM PUBLIC", [])

    try do
      assert {:ok, []} = guard.()
    after
      for [sig] <- sigs, do: R.query!("GRANT EXECUTE ON FUNCTION #{sig} TO PUBLIC", [])
      Workshop.Queries.Guard.forget(Workshop.QueryTestRepo)
    end
  end

  test "a caller's minute: real runs and running time are counted; cached answers are free" do
    run = fn ms ->
      fn _ ->
        Process.sleep(ms)
        {:ok, %{columns: [], rows: [], truncated: false, ms: ms}}
      end
    end

    # Twenty-five seconds of others' runs is not this caller's.
    for i <- 1..3, do: assert({:ok, _, _} = Runs.run({100, i}, "x", false, "someone", run.(10)))

    for _ <- 1..100, do: assert({:ok, _, _} = Runs.run({100, 1}, "x", false, "me", run.(10)))

    for i <- 1..Workshop.Queries.runs_per_minute(),
        do: assert({:ok, _, _} = Runs.run({101, i}, "x", false, "me", run.(1)))

    assert Runs.run({102, 1}, "x", false, "me", run.(1)) == :limited
    assert {:ok, _, _} = Runs.run({102, 1}, "x", false, "another", run.(1))
  end

  # ---------- The re-review's cases ----------

  @attack "select 1 as a) workshop_query) x) dummy, (select x.big as j, 0 as n, 0 as len from " <>
            "(select workshop_query.big from (select repeat('x',10000000) as big from generate_series(1,20)"

  test "saved SQL cannot close the wrapper: prepared alone first, and the wrapper's names are fresh each run" do
    for sql <- [
          @attack,
          "select 1) q",
          "select 1 as a) workshop_query) x) w where true or (select 1",
          "select 1 as a)) )"
        ] do
      {result, mb} = peak_mb(fn -> Runner.run(sql) end)
      assert {:error, sentence} = result
      assert sentence =~ "syntax error", sentence
      assert mb < 40
    end

    # Legitimate SQL with the old names, parentheses in strings, comments
    # and dollar quotes runs as written.
    sql = """
    WITH workshop_query AS (SELECT (1 + (2 * 3)) AS x) -- a comment with ) and (
    SELECT x, 'workshop_query) x) w' AS s, $$a ) b$$ AS d, /* ) */ (SELECT count(*) FROM (VALUES (1), (2)) v(n)) AS c
    FROM workshop_query
    """

    assert {:ok,
            %{columns: ["x", "s", "d", "c"], rows: [[7, "workshop_query) x) w", "a ) b", 2]]}} =
             Runner.run(sql)

    # A comment closing with ) at the end, a trailing semicolon.
    assert {:ok, %{rows: [[1]]}} = Runner.run("SELECT 1 AS n -- done )")
    assert {:ok, %{rows: [[1]]}} = Runner.run("SELECT 1 AS n;")
  end

  test "the prepare runs nothing; statements valid alone but not queries are still refused" do
    {us, {:error, sentence}} =
      :timer.tc(fn -> Runner.run("SELECT pg_sleep(5) AS z, (SELECT 1 FROM nothing_here)") end)

    assert sentence =~ "nothing_here"
    assert us < 500_000

    # Prepared and never executed: the row is not written, and a write
    # still fails at the wrapper.
    for sql <- [
          "INSERT INTO ws_runner_probe (word) VALUES ('pwned') RETURNING id",
          "UPDATE ws_runner_probe SET word = 'pwned' RETURNING id",
          "DELETE FROM ws_runner_probe RETURNING id",
          "DO $$ BEGIN PERFORM 1; END $$",
          "CALL nothing()",
          "EXPLAIN ANALYZE INSERT INTO ws_runner_probe (word) VALUES ('pwned')",
          "COPY ws_runner_probe TO STDOUT",
          "SELECT 1; SELECT 2"
        ] do
      assert {:error, _} = Runner.run(sql), sql
    end

    assert R.query!("SELECT count(*) FROM ws_runner_probe WHERE word = 'pwned'", []).rows == [[0]]
    # No prepared statement left on any connection of the pool.
    for _ <- 1..6,
        do:
          assert(
            Workshop.QueryTestRepo.query!(
              "SELECT count(*) FROM pg_prepared_statements WHERE name LIKE 's\\_%'",
              []
            ).rows == [[0]]
          )
  end

  test "very long numbers and huge exponents show as their text; the run does not fail" do
    big = String.duplicate("9", 5000)

    assert {:ok, %{rows: [[n, e, j, f]]}} =
             Runner.run(
               "SELECT #{big}::numeric AS n, 1e6000::numeric AS e, '{\"a\": 1e6000}'::json AS j, 1e300::float8 AS f"
             )

    assert String.starts_with?(n, "9999") and String.ends_with?(n, "…")
    assert String.starts_with?(e, "1") and String.ends_with?(e, "…")
    assert j == ~s({"a":1e6000})
    assert f == "1e+300"
    assert {:ok, %{rows: [[1.5, "12.340"]]}} = Runner.run("SELECT 1.5::float8 AS f, 12.340 AS d")
  end

  @tag :pg_superuser
  test "every role the session can become is checked: a NOINHERIT chain up to a superuser, and SET ROLE down from one" do
    R.query!("DROP ROLE IF EXISTS ws_chain_mid", [])
    R.query!("DROP ROLE IF EXISTS ws_chain_admin", [])
    R.query!("CREATE ROLE ws_chain_admin NOLOGIN SUPERUSER", [])
    R.query!("CREATE ROLE ws_chain_mid NOLOGIN NOINHERIT", [])
    R.query!("GRANT ws_chain_admin TO ws_chain_mid", [])
    R.query!("GRANT ws_chain_mid TO ws_query_test", [])
    R.query!("ALTER ROLE ws_query_test NOINHERIT", [])

    try do
      Workshop.Queries.Guard.forget(Workshop.QueryTestRepo)

      assert {:off,
              "Queries are off: this app's database role can become ws_chain_admin, a superuser." <>
                _} =
               Runner.run(
                 "SELECT set_config('role', 'ws_chain_admin', true), query_to_xml('select pg_read_file(''postgresql.conf'')', false, false, '')"
               )
    after
      R.query!("ALTER ROLE ws_query_test INHERIT", [])
      R.query!("DROP ROLE ws_chain_mid", [])
      R.query!("DROP ROLE ws_chain_admin", [])
      Workshop.Queries.Guard.forget(Workshop.QueryTestRepo)
    end

    # A host connected as a superuser that SET ROLEs down: still a superuser's session.
    R.checkout(fn ->
      R.query!("SET ROLE ws_query_test", [])

      try do
        Workshop.Queries.Guard.forget(R)
        assert {:off, sentence} = Workshop.Queries.Guard.check(R, &R.query/2)
        assert sentence =~ "superuser"
      after
        R.query!("RESET ROLE", [])
        Workshop.Queries.Guard.forget(R)
      end
    end)

    # An ordinary standalone login role: allowed.
    assert {:ok, _} =
             Workshop.Queries.Guard.check(Workshop.QueryTestRepo, &Workshop.QueryTestRepo.query/2)
  end

  # ---------- The third review's cases ----------

  test "a write is refused before the database sees it: the first word must be a query's" do
    for sql <- [
          "UPDATE ws_runner_probe SET word = 'x'",
          "  insert into ws_runner_probe (word) values ('x')",
          "-- a comment\nDELETE FROM ws_runner_probe",
          "/* a /* nested */ comment */ MERGE INTO ws_runner_probe t USING (SELECT 1 AS id) s ON t.id = s.id WHEN MATCHED THEN DELETE",
          "DO $$ BEGIN END $$",
          "CALL nothing()",
          "EXPLAIN ANALYZE DELETE FROM ws_runner_probe",
          "COPY ws_runner_probe TO STDOUT",
          "selectx 1",
          "/* unclosed SELECT 1"
        ] do
      assert Runner.run(sql) == {:error, Workshop.Queries.not_a_query()}, sql
      assert Workshop.Queries.check_sql(sql) == {:error, Workshop.Queries.not_a_query()}, sql
    end

    for sql <- [
          "-- the count\nSELECT 1 AS n",
          "/* a /* nested */ note */ select 1 AS n",
          "with x AS (SELECT 1 AS n) SELECT n FROM x",
          "(SELECT 1 AS n)",
          "VALUES (1)",
          "TABLE ws_runner_probe"
        ] do
      assert {:ok, _} = Runner.run(sql), sql
      assert {:ok, _} = Workshop.Queries.check_sql(sql), sql
    end
  end

  test "the prepare holds no lock past itself: its transaction ends before the run's opens" do
    sql = "WITH x AS (DELETE FROM ws_runner_probe RETURNING id) SELECT * FROM x"
    assert {:error, _} = Runner.run(sql)

    locks = fn repo ->
      repo.query!(
        "SELECT count(*) FROM pg_locks WHERE pid = pg_backend_pid() AND relation = 'ws_runner_probe'::regclass",
        []
      ).rows
    end

    Workshop.QueryTestRepo.checkout(fn ->
      # Analysing the write does take a lock (why it is alone and short) ...
      Workshop.QueryTestRepo.transaction(fn ->
        Workshop.QueryTestRepo.query!("PREPARE ws_probe_lock AS " <> sql, [])
        assert locks.(Workshop.QueryTestRepo) == [[1]]
        Workshop.QueryTestRepo.query!("DEALLOCATE ws_probe_lock", [])
        Workshop.QueryTestRepo.rollback(:done)
      end)

      # ... and the run's prepare leaves none behind it.
      assert :ok =
               Runner.prepared(Workshop.QueryTestRepo, sql, Workshop.Queries.fresh_tag(), 1_000)

      assert locks.(Workshop.QueryTestRepo) == [[0]]
    end)

    assert R.query!("SELECT count(*) FROM ws_runner_probe", []).rows == [[2]]
  end

  test "a json value cannot pass for a number: the marker is fresh each run" do
    forged = ~S({"a":"\u0000number:1,\"evil\":2"})

    assert {:ok, %{rows: [[top, nested]]}} =
             Runner.run(
               "SELECT '\"\\u0000number:1,\\\"evil\\\":2\"'::json AS t, '#{forged}'::json AS j"
             )

    refute nested == ~s({"a":1,"evil":2})
    assert nested =~ ~S(\u0000number:1,\"evil\":2)
    refute top == ~s(1,"evil":2)
  end

  test "a carriage return ends a line comment, as Postgres has it" do
    sql = "-- x\rDELETE FROM users WHERE id IN\n(select 1)"
    refute Workshop.Queries.query_start?(sql)
    assert Workshop.Queries.check_sql(sql) == {:error, Workshop.Queries.not_a_query()}
    assert Runner.run(sql) == {:error, Workshop.Queries.not_a_query()}
    assert {:ok, %{rows: [[1]]}} = Runner.run("-- the count\rSELECT 1 AS n")
  end

  # ---------- Connection poolers (0.12.2) ----------

  # Advisory locks held by any backend of the query role, seen from the
  # administrator's connection.
  defp role_advisory_locks do
    R.query!(
      "SELECT count(*) FROM pg_locks l JOIN pg_stat_activity a ON a.pid = l.pid " <>
        "WHERE l.locktype = 'advisory' AND a.usename = 'ws_query_test'",
      []
    ).rows
  end

  # Prepared statements on every connection of the query pool, each checked
  # out at once so each is a different connection.
  defp pool_prepared do
    1..6
    |> Enum.map(fn _ ->
      Task.async(fn ->
        Workshop.QueryTestRepo.checkout(fn ->
          [[n]] =
            Workshop.QueryTestRepo.query!("SELECT count(*) FROM pg_prepared_statements", []).rows

          Process.sleep(150)
          n
        end)
      end)
    end)
    |> Enum.map(&Task.await/1)
    |> Enum.sum()
  end

  test "a session advisory lock a query takes is released inside its own transaction: answered, failed or timed out" do
    assert role_advisory_locks() == [[0]]

    assert {:ok, %{rows: [[1]]}} =
             Runner.run("SELECT 1 AS n FROM (SELECT pg_advisory_lock(4201)) x")

    assert role_advisory_locks() == [[0]]

    assert {:error, sentence} =
             Runner.run("SELECT pg_advisory_lock(4202)::text || (1 / 0)::text AS x")

    assert sentence =~ "division by zero"
    assert role_advisory_locks() == [[0]]

    assert {:error, sentence} =
             Runner.run("SELECT pg_advisory_lock(4203)::text AS l, pg_sleep(3) AS z")

    assert sentence =~ "ran past"
    assert role_advisory_locks() == [[0]]

    # A failed prepare and a good one leave no prepared statement anywhere.
    assert {:error, _} = Runner.run("SELECT nothing_here")
    assert pool_prepared() == 0
  end

  test "every statement of a run but the role check is inside a transaction (one server connection behind a pooler)" do
    me = self()
    id = "runner-statements-#{System.unique_integer()}"

    :telemetry.attach(
      id,
      [:workshop, :query_test_repo, :query],
      fn _, _, meta, _ ->
        send(me, {:statement, String.slice(meta.query, 0, 40)})
      end,
      nil
    )

    try do
      assert {:ok, _} = Runner.run("SELECT 1 AS n FROM (SELECT pg_advisory_lock(4204)) x")
    after
      :telemetry.detach(id)
    end

    # The guard's catalog query first (role facts, any connection of the
    # role will do); then two transactions and nothing outside them.
    assert ["WITH r AS" <> _ | statements] = collect([])
    assert [prepare, run] = transactions(statements, [])
    assert Enum.any?(prepare, &String.starts_with?(&1, "PREPARE s_"))
    assert Enum.any?(prepare, &String.starts_with?(&1, "DEALLOCATE s_"))
    assert List.last(run) == "SELECT pg_advisory_unlock_all()"
  end

  # Statements grouped by transaction; a statement outside one fails.
  defp transactions([], acc), do: Enum.reverse(acc)

  defp transactions(["begin" | rest], acc) do
    {inside, ["rollback" | after_it]} =
      Enum.split_while(rest, &(&1 not in ["rollback", "commit"]))

    transactions(after_it, [inside | acc])
  end

  defp collect(acc) do
    receive do
      {:statement, q} -> collect([q | acc])
    after
      100 -> Enum.reverse(acc)
    end
  end
end
