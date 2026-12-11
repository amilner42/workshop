defmodule Workshop.Web.QueriesTest do
  @moduledoc """
  Saved queries' doors (docs/workshop.md, "Queries"): every caller (a
  guest, an account with no role, a read-only view, a member, an owner, a
  builder's token, the deployer's token) at every door; versions with a
  why; `base`; restore; delete and undelete; the docs that use a query;
  running one; the note on every agent answer that carries SQL or rows.
  """
  use Workshop.ConnCase, async: false

  # Runs as the plain role ws_query_test (test_helper.exs).
  @moduletag :pg_query_role

  import Workshop.DoorFixtures

  @api "/papi/workshop"

  setup do
    Workshop.Queries.Runs.clear()
    :ok
  end

  defp builder do
    member = account("member")
    Repo.query!("UPDATE users SET name = 'Bo' WHERE id = $1::text::uuid", [member.id])
    {:ok, %{token: token}} = Workshop.Agents.mint("Bo", true)
    token
  end

  @series "SELECT g AS day, g * 10 AS n FROM generate_series(1, 3) g"

  defp new_query(who, fields \\ %{}) do
    body =
      Map.merge(
        %{
          "name" => "by-day",
          "description" => "Three days.",
          "sql" => @series,
          "why" => "A start."
        },
        fields
      )

    case who do
      {:agent, token} -> agent_post("/queries", body, token)
      user -> person_post(user, "/queries", body)
    end
  end

  test "nobody without a role reaches a door: the unknown answer" do
    plain = account(nil)
    owner = account("owner")
    _ = new_query(owner) |> ok!()

    gets = ["/queries", "/queries/by-day", "/queries/by-day/history", "/queries/by-day/docs"]

    posts =
      ~w(/queries /queries/by-day /queries/by-day/restore /queries/by-day/delete /queries/by-day/undelete /queries/by-day/run)

    for conn <- [guest(), signed_in(plain), signed_in(owner, viewing: true)] do
      for path <- gets do
        assert unknown_answer(fn ->
                 conn
                 |> Phoenix.ConnTest.recycle()
                 |> Phoenix.ConnTest.dispatch(@endpoint, :get, @api <> path, nil)
               end) == {:unknown, 404},
               path
      end

      for path <- posts do
        assert unknown_answer(fn ->
                 conn |> Phoenix.ConnTest.recycle() |> post(@api <> path, %{"why" => "x"})
               end) ==
                 {:unknown, 404},
               path
      end
    end
  end

  test "a member, an owner, a builder and the deployer all read, write and run; each version says who and why" do
    member = account("member")
    owner = account("owner")
    b = builder()
    note = Workshop.Queries.note()

    q = new_query(member) |> ok!() |> Map.fetch!("query")
    assert %{"name" => "by-day", "version" => 1, "why" => "A start."} = q
    assert q["by"]["role_at_write"] == "member"
    refute Map.has_key?(person_get(member, "/queries/by-day") |> ok!(), "note")

    saved =
      person_post(owner, "/queries/by-day", %{
        "base" => 1,
        "sql" => @series <> " ORDER BY g DESC",
        "why" => "Newest first."
      })
      |> ok!()

    assert saved["query"]["version"] == 2

    stale =
      person_post(owner, "/queries/by-day", %{"base" => 1, "sql" => "SELECT 1", "why" => "w"})

    assert {409, "changed"} = refused(stale)

    edited =
      agent_post(
        "/queries/by-day",
        %{"base" => 2, "description" => "Three days, newest first.", "why" => "Said so."},
        b
      )
      |> ok!()

    assert edited["query"]["by"]["kind"] == "builder"
    assert edited["note"] == note

    restored =
      agent_post("/queries/by-day/restore", %{"version" => 1, "why" => "Restored v1."}) |> ok!()

    assert restored["query"]["version"] == 4
    assert restored["query"]["sql"] == @series

    history = agent_get("/queries/by-day/history", b) |> ok!()

    assert Enum.map(history["versions"], & &1["why"]) == [
             "Restored v1.",
             "Said so.",
             "Newest first.",
             "A start."
           ]

    assert history["note"] == note

    assert agent_get("/queries/by-day?v=2") |> ok!() |> get_in(["query", "sql"]) =~ "DESC"

    list = person_get(owner, "/queries") |> ok!()
    assert [%{"name" => "by-day", "docs" => 0}] = list["queries"]

    # Running: the rows, as people and agents get them.
    run = person_post(member, "/queries/by-day/run", %{}) |> ok!()

    assert %{
             "columns" => ["day", "n"],
             "rows" => [[1, 10], [2, 20], [3, 30]],
             "truncated" => false
           } = run["run"]

    assert agent_post("/queries/by-day/run", %{}, b) |> ok!() |> Map.fetch!("note") == note
  end

  test "names are checked and kept; a why is required of everyone; a taken name is refused" do
    owner = account("owner")
    assert {422, _} = new_query(owner, %{"name" => "By Day"}) |> refused()
    assert {422, _} = new_query(owner, %{"name" => "1day"}) |> refused()
    assert {422, _} = new_query(owner, %{"why" => ""}) |> refused()
    assert {422, _} = new_query(owner, %{"description" => "a\tb"}) |> refused()
    assert {422, _} = new_query(owner, %{"sql" => String.duplicate("x", 10_001)}) |> refused()

    assert {422, _} =
             agent_post("/queries", %{"name" => "x", "description" => "d", "sql" => "SELECT 1"})
             |> refused()

    _ = new_query(owner) |> ok!()
    assert {409, "taken"} = new_query(owner) |> refused()

    # The name never changes: a save carries none.
    saved =
      person_post(owner, "/queries/by-day", %{
        "base" => 1,
        "name" => "other",
        "why" => "w",
        "sql" => "SELECT 2"
      })
      |> ok!()

    assert saved["query"]["name"] == "by-day"
  end

  test "delete and undelete are versions; a deleted query refuses saves and runs" do
    owner = account("owner")
    _ = new_query(owner) |> ok!()
    deleted = person_post(owner, "/queries/by-day/delete", %{"why" => "Old."}) |> ok!()
    assert deleted["query"]["deleted"]

    assert {409, "unchanged"} =
             person_post(owner, "/queries/by-day/delete", %{"why" => "x"}) |> refused()

    assert {409, "deleted"} =
             person_post(owner, "/queries/by-day", %{
               "base" => 2,
               "sql" => "SELECT 1",
               "why" => "w"
             })
             |> refused()

    assert {409, "deleted"} = person_post(owner, "/queries/by-day/run", %{}) |> refused()
    assert {409, "taken"} = new_query(owner) |> refused()
    back = agent_post("/queries/by-day/undelete", %{"why" => "Back."}) |> ok!()
    refute back["query"]["deleted"]
  end

  test "which docs use a query: the current docs whose chart blocks name it" do
    owner = account("owner")
    _ = new_query(owner) |> ok!()

    chart = "Intro.\n\n```chart\nquery: by-day\ndraw: line\nx: day\ny: n\n```\n"

    for {title, body} <- [
          {"Uses it", chart},
          {"Names another", "```chart\nquery: by-day-2\n```"},
          {"Plain", "query by-day"}
        ] do
      person_post(owner, "/docs", %{"title" => title, "body" => body, "why" => "w"}) |> ok!()
    end

    assert person_get(owner, "/queries/by-day/docs") |> ok!() |> Map.fetch!("docs") ==
             [%{"slug" => "uses-it", "title" => "Uses it"}]

    assert [%{"docs" => 1}] = person_get(owner, "/queries") |> ok!() |> Map.fetch!("queries")
  end

  test "a failing query answers its error as the run's, not the door's" do
    owner = account("owner")
    _ = new_query(owner, %{"sql" => "SELECT * FROM no_such_table"}) |> ok!()
    run = person_post(owner, "/queries/by-day/run", %{}) |> ok!()
    assert run["run"]["error"] =~ ~s(relation "no_such_table" does not exist)
    refute Map.has_key?(run["run"], "rows")
  end

  test "the log warning to owners and the deployer alone" do
    owner = account("owner")
    member = account("member")
    _ = new_query(owner) |> ok!()

    # The plain role: on; the warning (pg_logical_emit_message) to an owner and the deployer.
    assert %{"off" => nil, "warnings" => [w]} = person_get(owner, "/queries") |> ok!()
    assert w =~ "pg_logical_emit_message"
    assert %{"off" => nil, "warnings" => [_]} = agent_get("/queries") |> ok!()
    assert %{"off" => nil, "warnings" => []} = person_get(member, "/queries") |> ok!()
    assert %{"off" => nil, "warnings" => []} = agent_get("/queries", builder()) |> ok!()
  end

  @tag :pg_superuser
  test "a role that could do more than read: off for everyone at the list and the run; the reason to owners and the deployer" do
    owner = account("owner")
    member = account("member")
    _ = new_query(owner) |> ok!()

    Application.put_env(:workshop, :query_repo, Workshop.QueryAdminRepo)

    try do
      # A member and a builder: that queries are off, plainly.
      assert %{"off" => "Queries are switched off for this app."} =
               person_get(member, "/queries") |> ok!()

      assert %{"off" => "Queries are switched off for this app."} =
               agent_get("/queries", builder()) |> ok!()

      conn = person_post(member, "/queries/by-day/run", %{})
      assert {409, "queries_off"} = refused(conn)

      assert Jason.decode!(conn.resp_body)["error"]["message"] ==
               "Queries are switched off for this app."

      # An owner and the deployer: why, and where to look.
      assert %{"off" => off} = person_get(owner, "/queries") |> ok!()
      assert off =~ "superuser" and off =~ "docs/host.md"
      conn = person_post(owner, "/queries/by-day/run", %{})
      assert Jason.decode!(conn.resp_body)["error"]["message"] == off
      conn = agent_post("/queries/by-day/run", %{})
      assert {409, "queries_off"} = refused(conn)
      assert Jason.decode!(conn.resp_body)["error"]["message"] == off
    after
      Application.put_env(:workshop, :query_repo, Workshop.QueryTestRepo)
      Workshop.Queries.Guard.forget(Workshop.QueryAdminRepo)
    end
  end

  test "cached answers do not count against a caller's runs" do
    owner = account("owner")
    _ = new_query(owner) |> ok!()

    for _ <- 1..(Workshop.Queries.runs_per_minute() + 5),
        do:
          assert(
            %{"run" => %{"rows" => [_, _, _]}} =
              person_post(owner, "/queries/by-day/run", %{}) |> ok!()
          )
  end

  test "Run again is limited for every caller; a missing query is the unknown answer" do
    owner = account("owner")
    _ = new_query(owner) |> ok!()

    statuses =
      for _ <- 1..(Workshop.Queries.fresh_per_minute() + 1),
          do: person_post(owner, "/queries/by-day/run", %{"fresh" => true}).status

    assert List.last(statuses) == 429
    assert Enum.all?(Enum.drop(statuses, -1), &(&1 == 200))
    assert {404, _} = person_post(owner, "/queries/nothing/run", %{}) |> refused()
    assert {404, _} = person_get(owner, "/queries/by-day?v=99999999999") |> refused()
  end

  test "a writer's day of query versions is capped" do
    member = account("member")

    Repo.query!(
      "INSERT INTO workshop_queries (base_id, version, superseded, name, description, sql, why, actor_kind, actor_user, inserted_at) " <>
        "SELECT 900000 + g, 1, true, 'q' || g, 'd', 'SELECT 1', 'w', 'user', $2::text::uuid, now() AT TIME ZONE 'UTC' " <>
        "FROM generate_series(1, $1::int) g",
      [Workshop.Docs.person_day(), member.id]
    )

    assert {429, "docs_budget"} = new_query(member) |> refused()
  end

  test "an agent of no known kind is refused, never taken for the deployer" do
    assert_raise FunctionClauseError, fn ->
      Workshop.Handlers.Queries.create_json(
        {:ok, {:agent, %{kind: "other", id: 1, user_id: nil}}},
        %{
          "name" => "x",
          "description" => "d",
          "sql" => "SELECT 1",
          "why" => "w"
        }
      )
    end
  end
end
