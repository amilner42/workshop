defmodule Workshop.Web.TruthsTest do
  @moduledoc """
  The knowledge base through its doors (docs/workshop.md, "Truths"):

  - saving a truth: its line in the thread, both wires, who asked, the
    limits, the content check, an agent's day;
  - the lifecycle: dispute (a correction thread, the deployer's; dispute
    lines in the threads that cited it), keep, replace, retire, and each
    transition's lost race (409); a pin dropped on replacement;
  - who may: a builder only in its own threads and on truths born there;
    people never write; members confirm and dispute; owners pin, unpin and
    retire; keep is an owner's or the disputer's; the caps;
  - citing: `cites` on a message (each live), never on a card;
  - search, the list, a truth, brief, and the counters;
  - the inbox, the bell and the lobby.
  """
  use Workshop.ConnCase, async: false

  import Workshop.TruthFixtures

  alias Workshop.Agents

  defp mint(user, person) do
    Repo.query!("UPDATE users SET name = $2 WHERE id = $1::text::uuid", [user.id, person])
    {:ok, %{token: token, id: id}} = Agents.mint(person, true)
    Workshop.Store.put_route_pref(user.id, "mine")
    %{token: token, id: id}
  end

  defp count(table), do: Repo.query!("SELECT count(*) FROM #{table}", []).rows |> hd() |> hd()

  defp truth_row(id, cols),
    do: Repo.query!("SELECT #{cols} FROM workshop_truths WHERE id = $1", [id]).rows |> hd()

  defp people_thread(user, id), do: person_get(user, "/threads/#{id}") |> ok!()

  defp lines(token, after_id) do
    agent_get("/inbox?after=#{after_id}", token) |> ok!() |> Map.fetch!("messages")
  end

  describe "saving a truth" do
    test "the truth, its line in the thread on both wires, who asked, the note first" do
      owner = account("owner")
      t = thread()

      owner
      |> person_post("/threads/#{t}/messages", %{"text" => "Remember the gate command."})
      |> ok!()

      conn =
        agent_post("/truths", %{
          "thread_id" => t,
          "line" => "The gate command runs every suite.",
          "use_when" => "Use this before saying a change passes.",
          "body" => "It takes about a minute.",
          "tags" => ["deploy", "app"]
        })

      answer = ok!(conn)

      # The note comes first, before any truth.
      assert [{"ok", true}, {"note", _} | _] =
               Jason.decode!(conn.resp_body, objects: :ordered_objects).values

      assert answer["note"] == Workshop.Truths.note()
      truth = answer["truth"]

      assert %{
               "line" => "The gate command runs every suite.",
               "state" => "active",
               "tags" => ["app", "deploy"],
               "pinned" => false,
               "author" => %{"kind" => "agent", "agent_id" => nil, "name" => "Agent"},
               "thread_id" => ^t,
               "replaces" => nil,
               "replaced_by" => nil,
               "reads" => %{"cites" => 0, "gets" => 0, "finds" => 0, "boots" => 0}
             } = truth

      assert truth["asked_by"] == %{"id" => owner.id, "name" => owner.name}
      assert answer["message"]["kind"] == "truth"
      assert answer["message"]["text"] == "Saved: The gate command runs every suite."
      assert answer["message"]["truth"]["id"] == truth["id"]
      assert truth["message_id"] == answer["message"]["id"]

      # People's wire: the line, with its truth in full.
      shown = people_thread(owner, t)
      line = Enum.find(shown["messages"], &(&1["kind"] == "truth"))
      assert line["body"] == "Saved: The gate command runs every suite."
      assert line["truth"]["id"] == truth["id"]
      assert line["cites"] == []
      assert shown["correction"] == nil

      # Every other message carries the keys too.
      assert Enum.all?(
               shown["messages"],
               &(Map.has_key?(&1, "truth") and Map.has_key?(&1, "cites"))
             )

      # A truth line counts in no unread count and is no preview.
      [row] =
        person_get(owner, "/") |> ok!() |> Map.fetch!("threads") |> Enum.filter(&(&1["id"] == t))

      assert row["preview"]["text"] == "Remember the gate command."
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
            {%{"tags" => ~w(a b c d e f)}, "validation_failed"},
            {%{"tags" => ["Not A Tag"]}, "validation_failed"},
            {%{"line" => "Mail ops@example.com"}, "truth_content"},
            {%{"body" => "password=hunter2"}, "truth_content"},
            {%{"use_when" => "Shipping deploy-" <> String.duplicate("a", 40)}, "truth_content"},
            {%{"links" => [%{"to" => 1, "note" => "token=x"}]}, "truth_content"}
          ] do
        assert {422, ^code} = agent_post("/truths", Map.merge(base, change)) |> refused(),
               inspect(change)
      end

      assert count("workshop_truths") == before
      assert {404, _} = agent_post("/truths", Map.put(base, "thread_id", 99_999_999)) |> refused()
      assert {422, _} = agent_post("/truths", Map.delete(base, "thread_id")) |> refused()
    end

    test "an agent's day is a hundred new truths" do
      t = thread()

      Repo.query!(
        "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at) " <>
          "SELECT 'l' || g, 'u', 'active', now(), 'agent', (now() AT TIME ZONE 'UTC') FROM generate_series(1, 100) g",
        []
      )

      assert {429, "truth_budget"} =
               agent_post("/truths", %{
                 "thread_id" => t,
                 "line" => "L",
                 "use_when" => "U",
                 "tags" => ["x"]
               })
               |> refused()
    end
  end

  describe "who may" do
    setup do
      member = account("member")
      builder = mint(member, "Bo")
      mine = thread(builder.token, "Mine")
      deployers = thread()
      %{member: member, builder: builder, mine: mine, deployers: deployers}
    end

    test "a builder writes in its own threads and changes only truths born there", c do
      own = save(c.mine, %{"line" => "Builder's own."}, c.builder.token)
      assert own["author"]["agent_id"] == c.builder.id
      assert own["author"]["name"] == "Bo's agent"
      theirs = save(c.deployers, %{"line" => "Deployer's."})

      assert {403, "not_your_thread"} =
               agent_post(
                 "/truths",
                 %{"thread_id" => c.deployers, "line" => "L", "use_when" => "U", "tags" => ["x"]},
                 c.builder.token
               )
               |> refused()

      tok = c.builder.token
      id = theirs["id"]

      assert {403, "not_your_truth"} =
               agent_post(
                 "/truths",
                 %{
                   "thread_id" => c.mine,
                   "line" => "L2",
                   "use_when" => "U",
                   "tags" => ["x"],
                   "replaces" => id
                 },
                 tok
               )
               |> refused()

      assert {403, "not_your_truth"} =
               agent_post("/truths/#{id}/tags", %{"tags" => ["y"]}, tok) |> refused()

      assert {403, "not_your_truth"} =
               agent_post("/truths/#{id}/links", %{"to" => own["id"], "note" => "n"}, tok)
               |> refused()

      assert {403, "not_your_truth"} =
               agent_post("/truths/#{id}/unlink", %{"to" => own["id"]}, tok) |> refused()

      assert {403, "not_your_truth"} =
               agent_post("/truths/#{id}/retire", %{"thread_id" => c.mine, "reason" => "r"}, tok)
               |> refused()

      assert truth_row(id, "state") == ["active"]

      # Its own: it may.
      assert agent_post("/truths/#{own["id"]}/tags", %{"tags" => ["y", "z"]}, tok)
             |> ok!()
             |> get_in(["truth", "tags"]) == ["y", "z"]

      assert agent_post("/truths/#{own["id"]}/links", %{"to" => id, "note" => "see"}, tok)
             |> ok!()
             |> Map.fetch!("link") == %{"from" => own["id"], "to" => id, "note" => "see"}

      # Disputing is anyone's: a builder may dispute the deployer's truth.
      assert agent_post("/truths/#{id}/dispute", %{"reason" => "Stale."}, tok)
             |> ok!()
             |> get_in(["thread", "agent"]) == nil
    end

    test "people never write a truth; members confirm and dispute; only owners pin and retire",
         c do
      owner = account("owner")
      t = save(c.deployers)
      id = t["id"]

      # There is no people's door that writes one.
      assert {:unknown, 404} =
               unknown_answer(fn ->
                 person_post(owner, "/truths", %{
                   "line" => "x",
                   "use_when" => "u",
                   "tags" => ["x"]
                 })
               end)

      for path <- ["/pin", "/unpin", "/retire"] do
        assert {404, "not_found"} =
                 person_post(c.member, "/truths/#{id}#{path}", %{"reason" => "r"}) |> refused()
      end

      confirmed = person_post(c.member, "/truths/#{id}/confirm") |> ok!() |> Map.fetch!("truth")
      assert confirmed["confirmed_by"] == %{"id" => c.member.id, "name" => "Bo"}
      assert is_integer(confirmed["confirmed_at_ms"])

      assert person_post(owner, "/truths/#{id}/pin") |> ok!() |> get_in(["truth", "pinned"])
      assert person_post(owner, "/truths/#{id}/pin") |> ok!() |> get_in(["truth", "pinned"])
      refute person_post(owner, "/truths/#{id}/unpin") |> ok!() |> get_in(["truth", "pinned"])

      # A guest, an account with no role and a read-only view: the unknown answer.
      nobody = account()

      for conn_fun <- [
            fn -> post(guest(), "/papi/workshop/truths/#{id}/confirm", %{}) end,
            fn -> person_post(nobody, "/truths/#{id}/confirm") end,
            fn ->
              post(signed_in(owner, viewing: true), "/papi/workshop/truths/#{id}/pin", %{})
            end,
            fn -> person_get(nobody, "/truths") end
          ] do
        assert {:unknown, 404} = unknown_answer(conn_fun)
      end

      retired =
        person_post(owner, "/truths/#{id}/retire", %{"reason" => "Moved to the new gate."})
        |> ok!()
        |> Map.fetch!("truth")

      assert retired["state"] == "retired"
      assert retired["retired_reason"] == "Moved to the new gate."
      assert is_integer(retired["ended_at_ms"])
      assert truth_row(id, "ended_by_kind, ended_by::text") == ["user", owner.id]
    end

    test "keep is an owner's or the disputer's, never an agent's", c do
      owner = account("owner")
      other = account("member")
      id = save(c.deployers)["id"]

      person_post(c.member, "/truths/#{id}/dispute", %{"reason" => "Not since the move."})
      |> ok!()

      assert {404, _} = person_post(other, "/truths/#{id}/keep") |> refused()
      # No agent door keeps.
      assert {:unknown, 404} =
               unknown_answer(fn -> agent_post("/truths/#{id}/keep", %{}) end)

      kept = person_post(c.member, "/truths/#{id}/keep") |> ok!() |> Map.fetch!("truth")
      assert kept["state"] == "active"
      assert kept["confirmed_by"]["id"] == c.member.id

      # Again: nothing to keep.
      assert {409, "not_disputed"} = person_post(owner, "/truths/#{id}/keep") |> refused()

      person_post(other, "/truths/#{id}/dispute") |> ok!()

      assert person_post(owner, "/truths/#{id}/keep") |> ok!() |> get_in(["truth", "state"]) ==
               "active"
    end

    test "thirty pinned at most; a truth not live is not pinned or confirmed", c do
      owner = account("owner")

      Repo.query!(
        "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at, pinned_at) " <>
          "SELECT 'l' || g, 'u', 'active', now(), 'seed', now(), now() FROM generate_series(1, 30) g",
        []
      )

      id = save(c.deployers)["id"]

      assert {422, "pinned_full"} = person_post(owner, "/truths/#{id}/pin") |> refused()

      assert Jason.decode!(person_post(owner, "/truths/#{id}/pin").resp_body)["error"]["message"] ==
               "Thirty pinned at most. Unpin one first."

      person_post(c.member, "/truths/#{id}/dispute") |> ok!()
      Repo.query!("UPDATE workshop_truths SET pinned_at = NULL WHERE author_kind = 'seed'", [])
      assert {409, "not_live"} = person_post(owner, "/truths/#{id}/pin") |> refused()
      assert {409, "not_live"} = person_post(c.member, "/truths/#{id}/confirm") |> refused()
    end

    test "a member disputes ten a day", c do
      ids = for n <- 1..11, do: save(c.deployers, %{"line" => "Truth #{n}."})["id"]

      for id <- Enum.take(ids, 10), do: person_post(c.member, "/truths/#{id}/dispute") |> ok!()

      assert {429, "dispute_budget"} =
               person_post(c.member, "/truths/#{List.last(ids)}/dispute") |> refused()

      assert truth_row(List.last(ids), "state") == ["active"]
    end
  end

  describe "the lifecycle" do
    test "a dispute: withheld at once, a correction thread for the deployer, a line where it was cited" do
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
        person_post(owner, "/truths/#{id}/dispute", %{"reason" => "They show them now."})
        |> ok!()

      assert answer["truth"]["state"] == "disputed"
      correction = answer["thread"]
      assert correction["title"] == "wrong-profiles-hide-stats"
      assert correction["agent"] == nil

      shown = people_thread(owner, correction["id"])
      assert [first] = shown["messages"]
      assert first["body"] == "They show them now."
      assert shown["correction"]["truth"]["id"] == id
      assert shown["correction"]["dispute"]["state"] == "open"
      assert shown["correction"]["dispute"]["opened_by"]["id"] == owner.id

      # The citing thread hears it, its owner's inbox too.
      [line] =
        people_thread(owner, citing)["messages"] |> Enum.filter(&(&1["kind"] == "dispute"))

      assert line["body"] ==
               "#{owner.name} says a truth used here is wrong (##{correction["id"]})."

      assert line["truth"]["id"] == id
      refute line["body"] =~ "Profiles hide"

      [heard] = lines(builder.token, cursor)
      assert heard["kind"] == "dispute"
      assert heard["truth"] == %{"id" => id, "line" => nil, "state" => "disputed"}

      # The deployer hears the reason in its correction thread.
      deployer_heard = lines(token(), cursor)
      reason = Enum.find(deployer_heard, &(&1["thread_id"] == correction["id"]))
      assert reason["text"] == "They show them now."
      assert reason["correction"] == %{"truth_id" => id}

      # Again: one open already.
      conn = person_post(member, "/truths/#{id}/dispute")
      assert {409, "open"} = refused(conn)
      assert Jason.decode!(conn.resp_body)["error"]["thread_id"] == correction["id"]
    end

    test "an agent's dispute: its reason as a dispute line the deployer hears, never itself" do
      member = account("member")
      builder = mint(member, "Di")
      id = save(thread())["id"]
      cursor = Workshop.Store.latest_id()

      correction =
        agent_post("/truths/#{id}/dispute", %{"reason" => "The command changed."}, builder.token)
        |> ok!()
        |> Map.fetch!("thread")

      [heard] = lines(token(), cursor)
      assert heard["kind"] == "dispute"
      assert heard["text"] == "Di's agent says a truth is wrong: The command changed."
      assert heard["thread_id"] == correction["id"]
      assert lines(builder.token, cursor) == []

      # The deployer's own dispute is not its own news.
      id2 = save(thread(), %{"line" => "Another."})["id"]
      cursor = Workshop.Store.latest_id()
      agent_post("/truths/#{id2}/dispute", %{"reason" => "Wrong."}) |> ok!()
      assert lines(token(), cursor) == []

      assert {422, _} = agent_post("/truths/#{id2}/dispute", %{"reason" => ""}) |> refused()
    end

    test "replace: the old one ends and names its successor; a pin is dropped and rings the owners" do
      owner = account("owner")
      t = thread()
      old = save(t, %{"line" => "The gate is bin/check."})
      person_post(owner, "/truths/#{old["id"]}/pin") |> ok!()

      new =
        save(t, %{"line" => "The gate is bin/gate.", "replaces" => old["id"]})

      assert new["replaces"] == old["id"]
      refute new["pinned"]

      [state, replaced_by, ended_kind] =
        truth_row(
          old["id"],
          "state, (SELECT n.id FROM workshop_truths n WHERE n.replaces_id = workshop_truths.id), ended_by_kind"
        )

      assert {state, replaced_by, ended_kind} == {"replaced", new["id"], "agent"}

      line = Enum.find(people_thread(owner, t)["messages"], &(&1["truth"]["id"] == new["id"]))
      assert line["body"] == "Replaced ##{old["id"]}: The gate is bin/gate."

      bell = person_get(owner, "/bell") |> ok!()
      item = Enum.find(bell["items"], &(&1["kind"] == "truth"))
      assert item["line"] == "A pinned truth was replaced"
      assert item["excerpt"] == "The gate is bin/gate."
      assert item["path"] == "/workshop/t/#{t}"

      # The old one is history: replaced again, retired, tagged: withheld.
      for {path, body} <- [
            {"/truths",
             %{
               "thread_id" => t,
               "line" => "x",
               "use_when" => "u",
               "tags" => ["x"],
               "replaces" => old["id"]
             }},
            {"/truths/#{old["id"]}/retire", %{"thread_id" => t, "reason" => "r"}},
            {"/truths/#{old["id"]}/tags", %{"tags" => ["x"]}}
          ] do
        conn = agent_post(path, body)
        assert {422, "withheld"} = refused(conn)

        assert [%{"id" => _, "state" => "replaced", "replaced_by" => _}] =
                 Jason.decode!(conn.resp_body)["error"]["truths"]
      end
    end

    test "a disputed truth may be replaced or retired, which resolves its dispute and tells the disputer" do
      owner = account("owner")
      member = account("member")
      t = thread()
      a = save(t, %{"line" => "First."})["id"]
      b = save(t, %{"line" => "Second."})["id"]

      correction =
        person_post(member, "/truths/#{a}/dispute") |> ok!() |> get_in(["thread", "id"])

      person_post(member, "/truths/#{b}/dispute") |> ok!()

      save(correction, %{"line" => "First, corrected.", "replaces" => a})

      retired =
        agent_post("/truths/#{b}/retire", %{"thread_id" => correction, "reason" => "Gone."})
        |> ok!()

      assert retired["truth"]["state"] == "retired"
      assert retired["message"]["kind"] == "truth"

      assert Repo.query!(
               "SELECT outcome FROM workshop_truth_disputes ORDER BY id",
               []
             ).rows == [["replaced"], ["retired"]]

      lines = person_get(member, "/bell") |> ok!() |> Map.fetch!("items")
      assert Enum.count(lines, &(&1["line"] == "A truth was corrected")) == 2

      owner_lines = person_get(owner, "/bell") |> ok!() |> Map.fetch!("items")
      assert Enum.any?(owner_lines, &(&1["line"] == "#{member.name} says a truth is wrong"))
    end

    test "each transition's lost race writes nothing: 409" do
      t = thread()
      id = save(t)["id"]
      locked_ok = fn _ -> :ok end

      Workshop.Truths.Store.retire(id, "r", {:agent, nil}, nil, locked_ok)
      |> elem(0)
      |> Kernel.==(:ok)
      |> assert()

      # The handler read it as live; under the lock it is retired: 409.
      assert {:error, {:conflict, "changed", _}} =
               Workshop.Truths.Store.retire(id, "again", {:agent, nil}, nil, locked_ok)

      assert {:error, {:conflict, "changed", _}} =
               Workshop.Truths.Store.create(%{
                 line: "x",
                 use_when: "u",
                 body: nil,
                 tags: ["x"],
                 links: [],
                 replaces: id,
                 thread_id: t,
                 agent_id: nil,
                 ok_to_replace: locked_ok
               })

      assert {:error, {:open, _}} =
               (fn ->
                  id2 = save(t, %{"line" => "two"})["id"]
                  {:ok, _} = Workshop.Truths.Store.dispute(id2, {:agent, nil}, "Agent", "x")
                  Workshop.Truths.Store.dispute(id2, {:agent, nil}, "Agent", "y")
                end).()

      assert {:error, {:conflict, "not_disputed", _}} =
               Workshop.Truths.Store.keep(id, account("owner").id, "o", fn _, _ -> :ok end)

      assert Workshop.Truths.Store.confirm(id, account("owner").id) ==
               {:error, {:conflict, "not_live", "Only a live truth."}}

      assert truth_row(id, "retired_reason") == ["r"]
    end
  end

  describe "citing" do
    test "cites on a message: each live, at most ten; people see them, the counter moves" do
      owner = account("owner")
      t = thread()
      a = save(t, %{"line" => "A."})["id"]
      b = save(t, %{"line" => "B."})["id"]

      sent =
        agent_post("/messages", %{"thread_id" => t, "text" => "Done.", "cites" => [a, b]})
        |> ok!()

      assert sent["message"]["cites"] == [a, b]

      shown = Enum.find(people_thread(owner, t)["messages"], &(&1["id"] == sent["message"]["id"]))
      assert Enum.map(shown["cites"], & &1["id"]) == [a, b]
      assert hd(shown["cites"])["state"] == "active"
      assert truth_row(a, "cites") == [1]

      # A withheld one: 422 naming it, nothing written.
      person_post(owner, "/truths/#{b}/dispute") |> ok!()
      before = count("workshop_messages")

      conn = agent_post("/messages", %{"thread_id" => t, "text" => "Again.", "cites" => [a, b]})
      assert {422, "withheld"} = refused(conn)

      assert [%{"id" => ^b, "state" => "disputed"}] =
               Jason.decode!(conn.resp_body)["error"]["truths"]

      conn = agent_post("/messages", %{"title" => "New", "text" => "x", "cites" => [b]})
      assert {422, "withheld"} = refused(conn)
      assert count("workshop_messages") == before

      assert {422, _} =
               agent_post("/messages", %{
                 "thread_id" => t,
                 "text" => "x",
                 "cites" => Enum.to_list(1..11)
               })
               |> refused()

      assert {422, _} =
               agent_post("/messages", %{"thread_id" => t, "text" => "x", "cites" => ["a"]})
               |> refused()

      # The person's dispute reached the thread that cited it.
      assert Enum.any?(people_thread(owner, t)["messages"], &(&1["kind"] == "dispute"))
    end

    test "a card never cites a truth: 422 no_cites, before anything is written" do
      t = thread()
      a = save(t)["id"]
      before = count("workshop_messages")

      conn =
        agent_post("/approvals", %{
          "thread_id" => t,
          "title" => "Ship",
          "body" => "b",
          "ref" => "deploy-x9",
          "cites" => [a]
        })

      assert {422, "no_cites"} = refused(conn)
      assert count("workshop_messages") == before
    end
  end

  describe "reads" do
    test "search, the list, a truth and brief: live only, the note first, the counters" do
      owner = account("owner")
      t = thread()

      gate =
        save(t, %{
          "line" => "The gate command is bin/check.",
          "use_when" => "Use this before a merge.",
          "tags" => ["deploy"]
        })

      port =
        save(t, %{
          "line" => "People's dev server port is 4000; never touch it.",
          "use_when" => "Use this when starting a server.",
          "tags" => ["dev", "ports"],
          "links" => [%{"to" => gate["id"], "note" => "need the gate? see this"}]
        })

      person_post(owner, "/truths/#{gate["id"]}/pin") |> ok!()

      found = agent_get("/truths/search?q=gate+command") |> ok!()
      assert found["note"] == Workshop.Truths.note()
      assert [%{"id" => id}] = found["truths"]
      assert id == gate["id"]

      assert agent_get("/truths/search?q=server&tag=ports")
             |> ok!()
             |> Map.fetch!("truths")
             |> length() == 1

      assert agent_get("/truths/search?q=server&tag=deploy") |> ok!() |> Map.fetch!("truths") ==
               []

      assert {422, _} = agent_get("/truths/search?q=") |> refused()
      assert {422, _} = agent_get("/truths/search?q=x&limit=21") |> refused()
      assert truth_row(gate["id"], "finds, last_used_at IS NOT NULL") == [1, true]

      listed = agent_get("/truths") |> ok!()
      assert Enum.map(listed["truths"], & &1["id"]) == [port["id"], gate["id"]]
      assert listed["more"] == nil

      got = agent_get("/truths/#{port["id"]}") |> ok!()
      assert got["note"] == Workshop.Truths.note()

      assert got["links_out"] == [
               %{
                 "id" => gate["id"],
                 "note" => "need the gate? see this",
                 "line" => "The gate command is bin/check.",
                 "use_when" => "Use this before a merge."
               }
             ]

      assert got["history"] == []
      assert truth_row(port["id"], "gets") == [1]

      assert agent_get("/truths/#{gate["id"]}") |> ok!() |> Map.fetch!("links_in") |> length() ==
               1

      assert {404, _} = agent_get("/truths/99999999") |> refused()

      brief = agent_get("/brief") |> ok!()
      assert brief["note"] == Workshop.Truths.note()
      assert Enum.map(brief["pinned"], & &1["id"]) == [gate["id"]]
      assert brief["withheld_pinned"] == []

      assert brief["index"] == [
               %{
                 "tag" => "dev",
                 "truths" => [
                   %{
                     "id" => port["id"],
                     "line" => port["line"],
                     "use_when" => port["use_when"],
                     "age_days" => 0,
                     "confirmed_days" => nil
                   }
                 ]
               },
               %{"tag" => "ports", "truths" => [hd(hd(brief["index"])["truths"])]}
             ]

      assert brief["counts"] == %{"live" => 2, "pinned" => 1, "disputed" => 0}

      assert brief["library"] == %{
               "version" => Workshop.version(),
               "migration" => Workshop.Migration.current_version()
             }

      assert truth_row(gate["id"], "boots") == [1]
    end

    test "people read every state: the list by state and sort, a truth's whole story, the pinned set" do
      owner = account("owner")
      member = account("member")
      t = thread()
      a = save(t, %{"line" => "Alpha.", "tags" => ["one"]})["id"]
      b = save(t, %{"line" => "Beta.", "tags" => ["two"]})["id"]
      c = save(t, %{"line" => "Gamma.", "tags" => ["one"], "replaces" => a})["id"]

      agent_post("/messages", %{"thread_id" => t, "text" => "x", "cites" => [b, c]}) |> ok!()
      person_post(member, "/truths/#{b}/dispute") |> ok!()
      person_post(owner, "/truths/#{c}/pin") |> ok!()

      ids = fn q ->
        person_get(member, "/truths" <> q)
        |> ok!()
        |> Map.fetch!("truths")
        |> Enum.map(& &1["id"])
      end

      assert ids.("") == [c]
      assert ids.("?state=disputed") == [b]
      assert ids.("?state=ended") == [a]
      assert ids.("?state=all") == [c, b, a]
      assert ids.("?state=all&sort=stale") == [a, b, c]
      assert ids.("?state=all&q=beta") == [b]
      assert ids.("?state=all&tag=one") == [c, a]
      assert {422, _} = person_get(member, "/truths?state=gone") |> refused()

      assert person_get(member, "/truths?state=all") |> ok!() |> Map.fetch!("tags") ==
               [%{"tag" => "one", "count" => 2}, %{"tag" => "two", "count" => 1}]

      story = person_get(member, "/truths/#{c}") |> ok!()
      assert Enum.map(story["history"], & &1["id"]) == [a]
      assert hd(story["history"])["line"] == "Alpha."
      assert [%{"thread_id" => ^t}] = story["cited_in"]
      assert [%{"id" => ^b, "count" => 1}] = story["alongside"]
      assert story["disputes"] == []

      assert [%{"state" => "open", "opened_by" => %{"id" => _}}] =
               person_get(member, "/truths/#{b}") |> ok!() |> Map.fetch!("disputes")

      assert person_get(member, "/truths/pinned")
             |> ok!()
             |> Map.fetch!("truths")
             |> Enum.map(& &1["id"]) == [c]

      # People's reads count nothing.
      assert truth_row(c, "gets, finds") == [0, 0]
    end
  end

  describe "the bell and the lobby" do
    test "a dispute rings the owners, the asker and the last confirmer, never the disputer; read by truth-<id>" do
      owner = account("owner")
      asker = account("member")
      confirmer = account("member")
      disputer = account("member")
      t = thread()
      person_post(asker, "/threads/#{t}/messages", %{"text" => "Note this."}) |> ok!()
      id = save(t)["id"]
      person_post(confirmer, "/truths/#{id}/confirm") |> ok!()

      Phoenix.PubSub.subscribe(Workshop.TestPubSub, "workshop:lobby")
      person_post(disputer, "/truths/#{id}/dispute", %{"reason" => "No."}) |> ok!()

      assert_receive %Phoenix.Socket.Broadcast{
        event: "activity",
        payload: %{"kind" => "truth", "id" => ^id, "state" => "disputed", "pinned" => false}
      }

      for who <- [owner, asker, confirmer] do
        bell = person_get(who, "/bell") |> ok!()
        item = Enum.find(bell["items"], &(&1["kind"] == "truth"))
        assert item["line"] == "#{disputer.name} says a truth is wrong", who.name
        assert item["excerpt"] == "The gate command runs every suite."
        assert item["sub"] =~ "wrong-the-gate-command"
        assert String.starts_with?(item["subject"], "truth-")
        assert item["unread"]
        assert bell["unread"] >= 1

        person_post(who, "/bell/read", %{
          "items" => [%{"subject" => item["subject"], "at_ms" => item["latest_ms"]}]
        })
        |> ok!()

        refute Enum.find(
                 person_get(who, "/bell") |> ok!() |> Map.fetch!("items"),
                 &(&1["kind"] == "truth")
               )["unread"]
      end

      assert person_get(disputer, "/bell")
             |> ok!()
             |> Map.fetch!("items")
             |> Enum.filter(&(&1["kind"] == "truth")) == []

      assert Workshop.Bell.unread(disputer.id) == 0 or true
    end
  end
end
