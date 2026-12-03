defmodule Workshop.Web.TruthsTest do
  @moduledoc """
  The knowledge base through its doors (docs/workshop.md, "Truths"),
  against its threat: a hostile member, or a stolen builder token, trying
  to steer or starve the deployer.

  - saving: both wires, the asker only as the agent names them, limits,
    the content check, each agent's day and a builder's live cap;
  - a builder never withholds: it flags; flags are seen, rung, promoted
    or dismissed; a builder writes no line outside its threads;
  - a builder changes only truths it wrote, never a pinned one, whoever
    owns the birth thread now; its pointers carry it and stay out of
    others' `links_in`;
  - correction threads are nobody's, titled by id, never moved;
  - confirmations by role; `brief`'s caps and its `unreviewed`;
    attribution; the switch; the lock order; the note; the bell.
  """
  use Workshop.ConnCase, async: false

  import Workshop.TruthFixtures

  alias Workshop.Agents
  alias Workshop.Truths.Store

  defp mint(user, person) do
    Repo.query!("UPDATE users SET name = $2 WHERE id = $1::text::uuid", [user.id, person])
    {:ok, %{token: token, id: id}} = Agents.mint(person, true)
    Workshop.Store.put_route_pref(user.id, "mine")
    %{token: token, id: id}
  end

  defp count(table, where \\ "TRUE"),
    do: Repo.query!("SELECT count(*) FROM #{table} WHERE #{where}", []).rows |> hd() |> hd()

  defp truth_row(id, cols),
    do: Repo.query!("SELECT #{cols} FROM workshop_truths WHERE id = $1", [id]).rows |> hd()

  defp people_thread(user, id), do: person_get(user, "/threads/#{id}") |> ok!()

  defp lines(token, after_id) do
    agent_get("/inbox?after=#{after_id}", token) |> ok!() |> Map.fetch!("messages")
  end

  defp seed_rows(n, extra_cols, extra_vals) do
    Repo.query!(
      "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at#{extra_cols}) " <>
        "SELECT 'Seeded line number ' || g, 'u', 'active', now(), 'agent', (now() AT TIME ZONE 'UTC')#{extra_vals} " <>
        "FROM generate_series(1, #{n}) g",
      []
    )
  end

  describe "saving a truth" do
    test "the truth and its line on both wires, attributed; the note first; asked_by only as named" do
      owner = account("owner")
      t = thread()

      said =
        person_post(owner, "/threads/#{t}/messages", %{"text" => "Remember the gate command."})
        |> ok!()

      conn =
        agent_post("/truths", %{
          "thread_id" => t,
          "line" => "The gate command runs every suite.",
          "use_when" => "Use this before saying a change passes.",
          "body" => "It takes about a minute.",
          "tags" => ["deploy", "app"],
          "asked" => said["message"]["id"]
        })

      answer = ok!(conn)

      assert [{"ok", true}, {"note", _} | _] =
               Jason.decode!(conn.resp_body, objects: :ordered_objects).values

      truth = answer["truth"]

      assert %{
               "state" => "active",
               "tags" => ["app", "deploy"],
               "author" => %{"kind" => "deployer", "agent_id" => nil, "name" => "Agent"},
               "confirmed" => nil,
               "reviewed" => false,
               "flags" => [],
               "thread_id" => ^t
             } = truth

      assert truth["asked_by"] == %{"id" => owner.id, "name" => owner.name}
      assert answer["message"]["text"] == "Saved: The gate command runs every suite."

      assert answer["message"]["truth"]["author"] == %{
               "kind" => "deployer",
               "agent_id" => nil,
               "name" => "Agent"
             }

      line = Enum.find(people_thread(owner, t)["messages"], &(&1["kind"] == "truth"))
      assert line["truth"]["id"] == truth["id"]
      assert line["author"]["kind"] == "agent"

      # asked: only a person's plain text in that same thread counts.
      other = thread()
      elsewhere = person_post(owner, "/threads/#{other}/messages", %{"text" => "x"}) |> ok!()
      member = account("member")

      aside =
        person_post(owner, "/threads/#{t}/messages", %{"text" => "@#{member.name} psst"}) |> ok!()

      agent_said = agent_post("/messages", %{"thread_id" => t, "text" => "ok"}) |> ok!()

      for asked <- [
            elsewhere["message"]["id"],
            aside["message"]["id"],
            agent_said["message"]["id"],
            99_999_999
          ] do
        assert save(t, %{"line" => "Line #{asked}.", "asked" => asked})["asked_by"] == nil
      end

      # Never inferred: without asked, nobody.
      assert save(t, %{"line" => "No asker."})["asked_by"] == nil
    end

    test "the words' limits and the content check refuse, writing nothing" do
      t = thread()
      before = count("workshop_truths")
      base = %{"thread_id" => t, "line" => "L", "use_when" => "U", "tags" => ["x"]}

      for {change, code} <- [
            {%{"line" => String.duplicate("x", 201)}, "validation_failed"},
            {%{"use_when" => String.duplicate("x", 121)}, "validation_failed"},
            {%{"body" => String.duplicate("x", 1201)}, "validation_failed"},
            {%{"tags" => []}, "validation_failed"},
            {%{"tags" => ["Not A Tag"]}, "validation_failed"},
            {%{"line" => "Mail ops@example.com"}, "truth_content"},
            {%{"body" => "password: hunter2"}, "truth_content"},
            {%{"use_when" => "Shipping deploy-" <> String.duplicate("a", 40)}, "truth_content"},
            {%{"links" => [%{"to" => 1, "note" => "token=abc"}]}, "truth_content"},
            {%{"asked" => "x"}, "validation_failed"}
          ] do
        assert {422, ^code} = agent_post("/truths", Map.merge(base, change)) |> refused(),
               inspect(change)
      end

      assert count("workshop_truths") == before
    end

    test "each agent's day: the deployer 100, a builder 20; a builder 200 live" do
      member = account("member")
      b = mint(member, "Gi")
      t = thread()
      mine = thread(b.token, "Mine")
      base = %{"line" => "L", "use_when" => "U", "tags" => ["x"]}

      seed_rows(100, "", "")

      assert {429, "truth_budget"} =
               agent_post("/truths", Map.put(base, "thread_id", t)) |> refused()

      seed_rows(20, ", agent_id", ", #{b.id}")

      assert {429, "truth_budget"} =
               agent_post("/truths", Map.put(base, "thread_id", mine), b.token) |> refused()

      Repo.query!(
        "UPDATE workshop_truths SET inserted_at = inserted_at - interval '2 days' WHERE agent_id = $1",
        [b.id]
      )

      assert agent_post("/truths", Map.put(base, "thread_id", mine), b.token) |> ok!()
      seed_rows(200, ", agent_id", ", #{b.id}")

      Repo.query!(
        "UPDATE workshop_truths SET inserted_at = inserted_at - interval '2 days' WHERE agent_id = $1",
        [b.id]
      )

      conn = agent_post("/truths", Map.put(base, "thread_id", mine), b.token)
      assert {429, "truth_budget"} = refused(conn)
      assert Jason.decode!(conn.resp_body)["error"]["message"] =~ "200 live truths"
    end
  end

  describe "a builder never withholds: it flags" do
    setup do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Bo")
      t = thread()
      citing = thread()
      w = save(t, %{"line" => "Pinned gate words.", "tags" => ["gate"]})
      person_post(owner, "/truths/#{w["id"]}/pin") |> ok!()

      agent_post("/messages", %{"thread_id" => citing, "text" => "x", "cites" => [w["id"]]})
      |> ok!()

      %{owner: owner, member: member, b: b, w: w["id"], t: t, citing: citing}
    end

    test "its dispute is a flag: the truth stays readable, no thread, no line; seen and rung",
         c do
      messages = count("workshop_messages")
      threads = count("workshop_threads")

      flagged =
        agent_post("/truths/#{c.w}/dispute", %{"reason" => "Looks stale to me."}, c.b.token)
        |> ok!()

      assert %{"id" => flag_id, "state" => "flagged"} = flagged["flag"]
      assert count("workshop_messages") == messages
      assert count("workshop_threads") == threads
      assert truth_row(c.w, "state") == ["active"]

      brief = agent_get("/brief") |> ok!()
      assert Enum.map(brief["pinned"], & &1["id"]) == [c.w]
      assert brief["counts"]["flagged"] == 1

      got = agent_get("/truths/#{c.w}") |> ok!()

      assert [%{"id" => ^flag_id, "reason" => "Looks stale to me.", "by" => by}] =
               got["truth"]["flags"]

      assert by == %{"kind" => "builder", "agent_id" => c.b.id, "name" => "Bo's agent"}

      [d] = person_get(c.member, "/truths/#{c.w}") |> ok!() |> Map.fetch!("disputes")
      assert d["state"] == "flagged"
      assert d["opened_by"]["kind"] == "builder"

      bell = person_get(c.owner, "/bell") |> ok!()
      assert Enum.count(bell["items"], &(&1["line"] == "Bo's agent flagged a truth")) == 1
      member_bell = person_get(c.member, "/bell") |> ok!()
      refute Enum.any?(member_bell["items"], &(&1["line"] =~ "flagged"))

      # Once a truth a builder; reasons checked; five a day.
      assert {409, "flagged"} =
               agent_post("/truths/#{c.w}/dispute", %{"reason" => "Again."}, c.b.token)
               |> refused()

      assert {422, "truth_content"} =
               agent_post(
                 "/truths/#{c.w}/dispute",
                 %{"reason" => "ask ops@example.com"},
                 c.b.token
               )
               |> refused()

      others = for n <- 1..5, do: save(c.t, %{"line" => "Other #{n}."})["id"]

      for id <- Enum.take(others, 4),
          do: agent_post("/truths/#{id}/dispute", %{"reason" => "r"}, c.b.token) |> ok!()

      assert {429, "dispute_budget"} =
               agent_post("/truths/#{List.last(others)}/dispute", %{"reason" => "r"}, c.b.token)
               |> refused()
    end

    test "a person or the deployer turns a flag into a dispute or dismisses it; a builder may not dismiss",
         c do
      agent_post("/truths/#{c.w}/dispute", %{"reason" => "Stale."}, c.b.token) |> ok!()

      assert {403, "deployer_only"} =
               agent_post("/truths/#{c.w}/dismiss", %{}, c.b.token) |> refused()

      agent_post("/truths/#{c.w}/dismiss", %{}) |> ok!()
      assert count("workshop_truth_disputes", "state = 'dismissed'") == 1

      agent_post("/truths/#{c.w}/dispute", %{"reason" => "Still stale."}, c.b.token) |> ok!()
      person_post(c.member, "/truths/#{c.w}/dismiss") |> ok!()
      assert count("workshop_truth_disputes", "state = 'dismissed'") == 2

      agent_post("/truths/#{c.w}/dispute", %{"reason" => "Third look."}, c.b.token) |> ok!()

      correction =
        agent_post("/truths/#{c.w}/dispute", %{"reason" => "Confirmed: it moved."})
        |> ok!()
        |> Map.fetch!("thread")

      assert truth_row(c.w, "state") == ["disputed"]
      assert count("workshop_truth_disputes", "state = 'promoted'") == 1
      assert correction["title"] == "wrong-#{c.w}"

      [opened] =
        Repo.query!(
          "SELECT opened_kind FROM workshop_truth_disputes WHERE state = 'open'",
          []
        ).rows

      assert opened == ["deployer"]
    end

    test "the deployer disputes twenty a day" do
      t = thread()
      id = save(t)["id"]

      Repo.query!(
        "INSERT INTO workshop_truth_disputes (truth_id, opened_kind, state, outcome, inserted_at) " <>
          "SELECT $1, 'deployer', 'resolved', 'kept', (now() AT TIME ZONE 'UTC') FROM generate_series(1, 20)",
        [id]
      )

      assert {429, "dispute_budget"} =
               agent_post("/truths/#{id}/dispute", %{"reason" => "r"}) |> refused()

      assert {422, "truth_content"} =
               person_post(account("member"), "/truths/#{id}/dispute", %{
                 "reason" => "key: AKIAABCDEFGHIJKLMNOP"
               })
               |> refused()
    end

    test "a builder writes no line in a thread it does not own: the store refuses it under the lock",
         c do
      assert {:error, {:forbidden, "not_your_thread", _}} =
               Store.create(%{
                 line: "x",
                 use_when: "u",
                 body: nil,
                 tags: ["x"],
                 links: [],
                 replaces: nil,
                 thread_id: c.t,
                 agent_id: c.b.id,
                 asked: nil,
                 ok_to_replace: fn _ -> :ok end
               })

      mine = thread(c.b.token, "Mine")
      own = save(mine, %{"line" => "Bo's."}, c.b.token)["id"]

      assert {:error, {:forbidden, "not_your_thread", _}} =
               Store.retire(own, "r", {:agent, c.b.id}, {c.t, c.b.id})

      assert truth_row(own, "state") == ["active"]
    end
  end

  describe "a builder changes only truths it wrote" do
    test "whoever owns the birth thread now: the move-the-thread-to-my-builder attack fails" do
      member = account("member")
      b = mint(member, "Bo")
      Workshop.Store.put_route_pref(member.id, "main")

      started =
        person_post(member, "/threads", %{"text" => "Where is the gate?"}) |> ok!()

      t = started["thread"]["id"]
      deployers = save(t, %{"line" => "The deployer's truth."})["id"]
      other = save(t, %{"line" => "Another of the deployer's."})["id"]
      person_post(member, "/threads/#{t}/agent", %{"to" => "mine"}) |> ok!()

      for {path, body} <- [
            {"/truths/#{deployers}/retire", %{"thread_id" => t, "reason" => "r"}},
            {"/truths/#{deployers}/tags", %{"tags" => ["x"]}},
            {"/truths/#{deployers}/links", %{"to" => other, "note" => "n"}},
            {"/truths/#{deployers}/unlink", %{"to" => other}},
            {"/truths",
             %{
               "thread_id" => t,
               "line" => "L",
               "use_when" => "U",
               "tags" => ["x"],
               "replaces" => deployers
             }}
          ] do
        assert {403, "not_your_truth"} = agent_post(path, body, b.token) |> refused(), path
      end

      assert truth_row(deployers, "state") == ["active"]

      # Its own, it may; pinned, it may not.
      own = save(t, %{"line" => "Bo wrote this."}, b.token)["id"]
      assert agent_post("/truths/#{own}/tags", %{"tags" => ["y"]}, b.token) |> ok!()
      person_post(account("owner"), "/truths/#{own}/pin") |> ok!()

      assert {403, "not_your_truth"} =
               agent_post("/truths/#{own}/tags", %{"tags" => ["z"]}, b.token) |> refused()
    end

    test "pointers: only from its own truths, carrying it, and kept out of others' links_in" do
      member = account("member")
      b = mint(member, "Bo")
      t = thread()
      mine = thread(b.token, "Mine")
      deployers = save(t, %{"line" => "Deployer's own words."})["id"]
      own = save(mine, %{"line" => "Bo's first."}, b.token)["id"]
      own2 = save(mine, %{"line" => "Bo's second."}, b.token)["id"]

      assert {403, "not_your_truth"} =
               agent_post("/truths/#{deployers}/links", %{"to" => own, "note" => "n"}, b.token)
               |> refused()

      link =
        agent_post("/truths/#{own}/links", %{"to" => deployers, "note" => "see it"}, b.token)
        |> ok!()
        |> Map.fetch!("link")

      assert link["by"] == %{"kind" => "builder", "agent_id" => b.id, "name" => "Bo's agent"}
      agent_post("/truths/#{own}/links", %{"to" => own2, "note" => "mine too"}, b.token) |> ok!()

      # The deployer's truth does not show a builder's pointer into it.
      assert agent_get("/truths/#{deployers}") |> ok!() |> Map.fetch!("links_in") == []

      [in_own2] = agent_get("/truths/#{own2}") |> ok!() |> Map.fetch!("links_in")
      assert in_own2["id"] == own
      assert in_own2["by"]["kind"] == "builder"

      [out] = agent_get("/truths/#{own}") |> ok!() |> Map.fetch!("links_out") |> Enum.take(1)
      assert out["author"]["kind"] == "deployer"
      assert out["by"]["agent_id"] == b.id
    end
  end

  describe "correction threads" do
    test "nobody's, titled by id, never moved: the member-disputes-then-moves attack fails" do
      owner = account("owner")
      member = account("member")
      _b = mint(member, "Bo")
      id = save(thread(), %{"line" => "Some words here."})["id"]

      corr =
        person_post(member, "/truths/#{id}/dispute", %{"reason" => "Wrong."})
        |> ok!()
        |> Map.fetch!("thread")

      assert corr["title"] == "wrong-#{id}"
      assert corr["started_by"] == nil
      assert corr["agent"] == nil

      assert {404, _} =
               person_post(member, "/threads/#{corr["id"]}/agent", %{"to" => "mine"}) |> refused()

      # To a builder: refused (422); to the main agent: it is there already (409).
      assert {422, _} =
               person_post(owner, "/threads/#{corr["id"]}/agent", %{"to" => "mine"}) |> refused()

      assert {409, _} =
               person_post(owner, "/threads/#{corr["id"]}/agent", %{"to" => "main"}) |> refused()

      assert {:error, :fixed} =
               Workshop.Store.move_thread(corr["id"], nil, owner.id, "Moved", fn _ -> :ok end)

      # The member's reason in it still reaches the deployer.
      assert Repo.query!("SELECT agent_id FROM workshop_threads WHERE id = $1", [corr["id"]]).rows ==
               [[nil]]
    end
  end

  describe "confirmations" do
    test "by role: an owner's is a review, a member's is not; never one's own builder's truth" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Bo")
      mine = thread(b.token, "Mine")
      t = thread()
      own = save(mine, %{"line" => "Bo saved this."}, b.token)["id"]
      d = save(t, %{"line" => "Deployer saved this."})["id"]

      assert {403, "own_agent"} = person_post(member, "/truths/#{own}/confirm") |> refused()

      by_member = person_post(member, "/truths/#{d}/confirm") |> ok!() |> Map.fetch!("truth")
      assert by_member["confirmed"] == %{"days" => 0, "by_role" => "member"}
      refute by_member["reviewed"]
      assert by_member["confirmed_by"]["role"] == "member"

      brief = agent_get("/brief") |> ok!()
      assert Enum.map(brief["unreviewed"]["truths"], & &1["id"]) == [own]
      refute Enum.any?(brief["index"]["truths"], &(&1["id"] == own))

      reviewed = person_post(owner, "/truths/#{own}/confirm") |> ok!() |> Map.fetch!("truth")
      assert reviewed["reviewed"]
      assert reviewed["confirmed"]["by_role"] == "owner"

      brief = agent_get("/brief") |> ok!()
      assert brief["unreviewed"]["truths"] == []
      assert Enum.any?(brief["index"]["truths"], &(&1["id"] == own))

      # A member's keep restores, but reviews nothing.
      other = account("member")
      x = save(t, %{"line" => "Kept by a member."})["id"]
      person_post(other, "/truths/#{x}/dispute") |> ok!()

      # Anyone else is told nothing of its state.
      assert {404, _} = person_post(member, "/truths/#{x}/keep") |> refused()
      assert {404, _} = person_post(member, "/truths/#{d}/keep") |> refused()

      kept = person_post(other, "/truths/#{x}/keep") |> ok!() |> Map.fetch!("truth")
      assert kept["state"] == "active"
      refute kept["reviewed"]
      assert kept["confirmed"]["by_role"] == "member"
      assert {409, "not_disputed"} = person_post(owner, "/truths/#{x}/keep") |> refused()
    end
  end

  describe "brief" do
    test "its caps: 300 in the index, each once with its tags, most cited first; per-tag counts; more" do
      Repo.query!(
        "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at, cites) " <>
          "SELECT 'Seeded line number ' || g, 'u', 'active', now(), 'agent', now(), g FROM generate_series(1, 305) g",
        []
      )

      Repo.query!(
        "INSERT INTO workshop_truth_tags (truth_id, tag) SELECT id, 'a' FROM workshop_truths " <>
          "UNION ALL SELECT id, 'b' FROM workshop_truths",
        []
      )

      brief = agent_get("/brief") |> ok!()
      index = brief["index"]
      assert length(index["truths"]) == 300
      assert index["more"] == true
      assert length(Enum.uniq_by(index["truths"], & &1["id"])) == 300
      assert hd(index["truths"])["line"] == "Seeded line number 305"
      assert hd(index["truths"])["tags"] == ["a", "b"]
      assert index["tags"] == [%{"tag" => "a", "count" => 305}, %{"tag" => "b", "count" => 305}]

      for one <- index["truths"] do
        assert Map.keys(one) |> Enum.sort() ==
                 ~w(age_days author confirmed id line tags use_when)
      end
    end
  end

  describe "the switch" do
    setup do
      on_exit(fn -> Application.put_env(:workshop, :truths, true) end)
      :ok
    end

    test "off: every write refused with truths_off, every read empty, whoami says so" do
      owner = account("owner")
      t = thread()
      id = save(t)["id"]
      Application.put_env(:workshop, :truths, false)

      assert agent_get("/whoami") |> ok!() |> Map.fetch!("truths") == "off"

      for {path, body} <- [
            {"/truths", %{"thread_id" => t, "line" => "L", "use_when" => "U", "tags" => ["x"]}},
            {"/truths/#{id}/tags", %{"tags" => ["x"]}},
            {"/truths/#{id}/dispute", %{"reason" => "r"}},
            {"/messages", %{"thread_id" => t, "text" => "x", "cites" => [id]}}
          ] do
        assert {409, "truths_off"} = agent_post(path, body) |> refused(), path
      end

      for path <- ["/confirm", "/dispute", "/pin"] do
        assert {409, "truths_off"} = person_post(owner, "/truths/#{id}#{path}") |> refused()
      end

      brief = agent_get("/brief") |> ok!()
      assert brief["pinned"] == [] and brief["index"]["truths"] == []
      assert agent_get("/truths/search?q=gate") |> ok!() |> Map.fetch!("truths") == []
      assert agent_get("/truths") |> ok!() |> Map.fetch!("truths") == []
      assert {404, _} = agent_get("/truths/#{id}") |> refused()
      assert person_get(owner, "/truths") |> ok!() |> Map.fetch!("truths") == []

      Application.put_env(:workshop, :truths, true)
      assert agent_get("/whoami") |> ok!() |> Map.fetch!("truths") == "on"
    end
  end

  describe "the lock order" do
    defp statements(fun) do
      ref = :telemetry_test.attach_event_handlers(self(), [[:workshop, :test_repo, :query]])

      try do
        fun.()
      after
        :telemetry.detach(ref)
      end

      collect([])
    end

    defp collect(acc) do
      receive do
        {[:workshop, :test_repo, :query], _, _, %{query: sql}} -> collect([sql | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    defp first(sqls, pattern), do: Enum.find_index(sqls, &(&1 =~ pattern))

    test "a citation and a dispute both lock the truth before they touch a thread" do
      t = thread()
      id = save(t)["id"]

      cite =
        statements(fn ->
          agent_post("/messages", %{"thread_id" => t, "text" => "x", "cites" => [id]}) |> ok!()
        end)

      truth_lock = first(cite, ~r/FROM workshop_truths t WHERE .*FOR SHARE/s)
      thread_write = first(cite, ~r/UPDATE workshop_threads SET last_message_at/)
      assert truth_lock && thread_write && truth_lock < thread_write

      dispute =
        statements(fn ->
          person_post(account("member"), "/truths/#{id}/dispute") |> ok!()
        end)

      truth_lock = first(dispute, ~r/FROM workshop_truths t WHERE t.id = \$1 FOR UPDATE/)
      thread_write = first(dispute, ~r/(INSERT INTO workshop_threads|UPDATE workshop_threads)/)
      assert truth_lock && thread_write && truth_lock < thread_write
    end
  end

  describe "the lifecycle" do
    test "a person's dispute: withheld at once, a correction thread, a line where it was cited" do
      owner = account("owner")
      member = account("member")
      builder = mint(member, "Cy")
      t = thread()
      id = save(t, %{"line" => "Profiles hide stats from visitors."})["id"]
      citing = thread(builder.token, "Profiles")

      agent_post(
        "/messages",
        %{"thread_id" => citing, "text" => "Hid them.", "cites" => [id]},
        builder.token
      )
      |> ok!()

      cursor = Workshop.Store.latest_id()

      answer =
        person_post(owner, "/truths/#{id}/dispute", %{"reason" => "They show them now."}) |> ok!()

      assert answer["truth"]["state"] == "disputed"
      correction = answer["thread"]

      shown = people_thread(owner, correction["id"])
      assert [first] = shown["messages"]
      assert first["body"] == "They show them now."
      assert shown["correction"]["dispute"]["opened_by"]["id"] == owner.id

      [line] = people_thread(owner, citing)["messages"] |> Enum.filter(&(&1["kind"] == "dispute"))

      assert line["body"] ==
               "#{owner.name} says a truth used here is wrong (##{correction["id"]})."

      inbox = agent_get("/inbox?after=#{cursor}", builder.token) |> ok!()
      assert inbox["note"] == Workshop.Truths.note()
      [heard] = inbox["messages"]
      assert heard["truth"]["line"] == nil
      assert heard["truth"]["author"]["kind"] == "deployer"

      reason = Enum.find(lines(token(), cursor), &(&1["thread_id"] == correction["id"]))
      assert reason["text"] == "They show them now."
      assert reason["correction"] == %{"truth_id" => id}

      read = agent_get("/threads/#{correction["id"]}") |> ok!()
      assert read["note"] == Workshop.Truths.note()
      assert read["correction"]["note"] == Workshop.Truths.note()
      assert read["correction"]["truth"]["disputed"] == true

      conn = person_post(member, "/truths/#{id}/dispute")
      assert {409, "open"} = refused(conn)
    end

    test "replace: the old ends and names its successor; a pin drops and rings the owners" do
      owner = account("owner")
      t = thread()
      old = save(t, %{"line" => "The gate is bin/check."})
      person_post(owner, "/truths/#{old["id"]}/pin") |> ok!()
      new = save(t, %{"line" => "The gate is bin/ci.", "replaces" => old["id"]})
      assert new["replaces"] == old["id"]
      refute new["pinned"]
      assert truth_row(old["id"], "state, ended_by_kind") == ["replaced", "agent"]

      item =
        person_get(owner, "/bell")
        |> ok!()
        |> Map.fetch!("items")
        |> Enum.find(&(&1["kind"] == "truth"))

      assert item["line"] == "A pinned truth was replaced"

      conn =
        agent_post("/truths", %{
          "thread_id" => t,
          "line" => "x",
          "use_when" => "u",
          "tags" => ["x"],
          "replaces" => old["id"]
        })

      assert {422, "withheld"} = refused(conn)
    end

    test "each transition's lost race writes nothing: 409" do
      t = thread()
      id = save(t)["id"]
      {:ok, _} = Store.retire(id, "r", {:agent, nil}, nil)
      assert {:error, {:conflict, "changed", _}} = Store.retire(id, "again", {:agent, nil}, nil)

      id2 = save(t, %{"line" => "two"})["id"]
      {:ok, _} = Store.dispute(id2, :deployer, "Agent", "x")
      assert {:error, {:open, _}} = Store.dispute(id2, :deployer, "Agent", "y")

      assert Store.confirm(id, account("owner").id, "owner") ==
               {:error, {:conflict, "not_live", "Only a live truth."}}
    end

    test "history: one query, fifty deep, then more" do
      t = thread()
      first = save(t, %{"line" => "Generation zero."})["id"]

      last =
        Enum.reduce(1..55, first, fn n, prev ->
          [[id]] =
            Repo.query!(
              "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at, replaces_id) " <>
                "VALUES ($1, 'u', 'active', now(), 'agent', now(), $2) RETURNING id",
              ["Generation #{n}.", prev]
            ).rows

          Repo.query!(
            "UPDATE workshop_truths SET state = 'replaced', valid_until = now() WHERE id = $1",
            [prev]
          )

          id
        end)

      got = agent_get("/truths/#{last}") |> ok!()
      assert length(got["history"]) == 50
      assert got["history_more"] == true

      assert Enum.all?(
               got["history"],
               &(Map.has_key?(&1, "author") and not Map.has_key?(&1, "line"))
             )
    end
  end

  describe "citing" do
    test "each live, at most ten; never on a card" do
      owner = account("owner")
      t = thread()
      a = save(t, %{"line" => "A."})["id"]

      sent =
        agent_post("/messages", %{"thread_id" => t, "text" => "Done.", "cites" => [a]}) |> ok!()

      assert sent["message"]["cites"] == [a]
      shown = Enum.find(people_thread(owner, t)["messages"], &(&1["id"] == sent["message"]["id"]))
      assert [%{"id" => ^a, "author" => %{"kind" => "deployer"}}] = shown["cites"]

      person_post(owner, "/truths/#{a}/dispute") |> ok!()

      assert {422, "withheld"} =
               agent_post("/messages", %{"thread_id" => t, "text" => "x", "cites" => [a]})
               |> refused()

      assert {422, "no_cites"} =
               agent_post("/approvals", %{
                 "thread_id" => t,
                 "title" => "Ship",
                 "body" => "b",
                 "ref" => "deploy-x9",
                 "cites" => [a]
               })
               |> refused()
    end
  end

  describe "the agent's wire" do
    test "whoami names the capability; an undecorated truth line fails closed" do
      assert agent_get("/whoami") |> ok!() |> Map.fetch!("truths") == "on"

      message = %{
        id: 1,
        thread_id: 2,
        author: :agent,
        kind: "truth",
        body: "Saved: secret words",
        replies: [],
        card: nil,
        images: [],
        inserted_ms: 1
      }

      json = Jason.encode!(Workshop.Wire.agent_message_json(message, "T"))
      refute json =~ "secret words"
      assert json =~ "withheld"
    end
  end

  describe "the bell, and what may leave through it" do
    test "a dispute rings the owners, the named asker and the last confirmer, never the disputer; it leaves by id" do
      owner = account("owner")
      asker = account("member")
      confirmer = account("member")
      disputer = account("member")
      t = thread()
      said = person_post(asker, "/threads/#{t}/messages", %{"text" => "Note this."}) |> ok!()

      id =
        save(t, %{"line" => "Quietly secret words here.", "asked" => said["message"]["id"]})["id"]

      person_post(confirmer, "/truths/#{id}/confirm") |> ok!()

      me = self()
      Workshop.TestStore.stub(:ring, fn event -> send(me, {:rang, event}) end)
      Phoenix.PubSub.subscribe(Workshop.TestPubSub, "workshop:lobby")
      person_post(disputer, "/truths/#{id}/dispute", %{"reason" => "No."}) |> ok!()

      assert_receive {:rang, {:truth_event, event_id}}
      assert_receive %Phoenix.Socket.Broadcast{payload: %{"kind" => "truth", "id" => ^id}}

      for who <- [owner, asker, confirmer] do
        item =
          person_get(who, "/bell")
          |> ok!()
          |> Map.fetch!("items")
          |> Enum.find(&(&1["kind"] == "truth"))

        assert item["line"] == "#{disputer.name} says a truth is wrong", who.name
        assert item["excerpt"] == "Truth ##{id}"
        assert item["sub"] == "wrong-#{id}"

        person_post(who, "/bell/read", %{
          "items" => [%{"subject" => item["subject"], "at_ms" => item["latest_ms"]}]
        })
        |> ok!()
      end

      refute Enum.any?(
               person_get(disputer, "/bell") |> ok!() |> Map.fetch!("items"),
               &(&1["kind"] == "truth")
             )

      # What Telegram would send for it: the entry's words, none of the truth's.
      entry = Workshop.Bell.truth_entry(owner.id, event_id)
      text = Workshop.Telegram.text(%{entry | unread: true}, true, "https://app.example.com")
      refute text =~ "secret words"
      assert text =~ "Truth ##{id}"
    end
  end
end
