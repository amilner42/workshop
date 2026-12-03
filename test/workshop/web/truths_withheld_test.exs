defmodule Workshop.Web.TruthsWithheldTest do
  @moduledoc """
  Read-time enforcement (docs/workshop.md, "Truths", "Read-time
  enforcement"): for each of disputed, retired and replaced, a truth that
  was pinned, tagged, linked from a live truth and cited is absent from
  `brief.pinned` (named in `withheld_pinned` only while disputed), from
  every tag of `brief.index`, from search for its exact words, from the
  list, 410 at `GET truths/:id`, `{id, note, withheld: true}` in the live
  truth's `links_out`, refused as a citation, a pointer's end and a
  replacement (but disputed, which may be replaced), and word-less on the
  agent's thread reads and inbox but in its own correction thread. Kept
  again, it is back in each.

  And a walk of every agent route: no answer carries its words, but its
  correction thread's read while disputed.
  """
  use Workshop.ConnCase, async: false

  import Workshop.TruthFixtures

  @line "Zebra quokka line words stand here."
  @use_when "Use this when zebra quokka matters."
  @body "Zebra quokka body words."

  defp words?(text),
    do: text =~ @line or text =~ @use_when or text =~ @body

  defp agent_mint(person) do
    user = account("member")
    Repo.query!("UPDATE users SET name = $2 WHERE id = $1::text::uuid", [user.id, person])
    {:ok, %{token: token}} = Workshop.Agents.mint(person, true)
    token
  end

  # The subject: pinned, tagged, linked from a live truth, cited in a
  # thread of a builder's; then taken out of `state`.
  defp setup_subject(state) do
    owner = account("owner")
    member = account("member")
    builder = agent_mint("Ed")
    born = thread()
    person_post(owner, "/threads/#{born}/messages", %{"text" => "Note this."}) |> ok!()

    w = save(born, %{"line" => @line, "use_when" => @use_when, "body" => @body, "tags" => ["zq"]})

    live =
      save(born, %{
        "line" => "A neighbour that stays.",
        "tags" => ["zq", "other"],
        "links" => [%{"to" => w["id"], "note" => "see the subject"}]
      })

    person_post(owner, "/truths/#{w["id"]}/pin") |> ok!()
    citing = thread(builder, "Citing")

    agent_post(
      "/messages",
      %{"thread_id" => citing, "text" => "Leaning on it.", "cites" => [w["id"]]},
      builder
    )
    |> ok!()

    {correction, successor} =
      case state do
        "disputed" ->
          c =
            person_post(member, "/truths/#{w["id"]}/dispute", %{"reason" => "It moved."}) |> ok!()

          {c["thread"]["id"], nil}

        "retired" ->
          person_post(owner, "/truths/#{w["id"]}/retire", %{"reason" => "Gone now."}) |> ok!()
          {nil, nil}

        "replaced" ->
          s =
            save(born, %{
              "line" => "The successor's own words.",
              "replaces" => w["id"],
              "tags" => ["zq"]
            })

          {nil, s["id"]}
      end

    %{
      owner: owner,
      member: member,
      builder: builder,
      w: w["id"],
      live: live["id"],
      born: born,
      citing: citing,
      correction: correction,
      successor: successor
    }
  end

  for state <- ~w(disputed retired replaced) do
    describe "a #{state} truth" do
      setup do
        setup_subject(unquote(state))
      end

      test "is not in brief: not pinned, in no tag; named by id only while disputed", c do
        conn = agent_get("/brief")
        brief = ok!(conn)
        refute words?(conn.resp_body)
        refute Enum.any?(brief["pinned"], &(&1["id"] == c.w))
        refute Enum.any?(brief["index"], fn i -> Enum.any?(i["truths"], &(&1["id"] == c.w)) end)

        assert brief["withheld_pinned"] ==
                 if(unquote(state) == "disputed", do: [c.w], else: [])

        # The neighbour is still there.
        assert Enum.any?(brief["index"], fn i -> Enum.any?(i["truths"], &(&1["id"] == c.live)) end)
      end

      test "is not found by search for its exact words, nor in the list", c do
        for q <- [@line, "zebra quokka", "quokka"] do
          conn = agent_get("/truths/search?q=" <> URI.encode_www_form(q))
          assert ok!(conn)["truths"] |> Enum.map(& &1["id"]) |> Enum.member?(c.w) == false
          refute words?(conn.resp_body)
        end

        conn = agent_get("/truths?tag=zq")
        refute Enum.any?(ok!(conn)["truths"], &(&1["id"] == c.w))
        refute words?(conn.resp_body)
      end

      test "is 410 at GET truths/:id, by id, state and successor alone", c do
        conn = agent_get("/truths/#{c.w}")
        assert {410, "withheld"} = refused(conn)
        refute words?(conn.resp_body)

        assert Jason.decode!(conn.resp_body)["error"]["truths"] == [
                 %{"id" => c.w, "state" => unquote(state), "replaced_by" => c.successor}
               ]

        # Its counter does not move: nothing was read.
        assert Repo.query!("SELECT gets FROM workshop_truths WHERE id = $1", [c.w]).rows == [[0]]
      end

      test "is a word-less pointer from a live truth, and out of links_in", c do
        conn = agent_get("/truths/#{c.live}")
        got = ok!(conn)
        refute words?(conn.resp_body)

        assert got["links_out"] == [
                 %{"id" => c.w, "note" => "see the subject", "withheld" => true}
               ]
      end

      test "is refused as a citation, a pointer's end, a tag change and, unless disputed, a replacement",
           c do
        for {path, body} <- [
              {"/messages", %{"thread_id" => c.born, "text" => "x", "cites" => [c.w]}},
              {"/truths/#{c.live}/links", %{"to" => c.w, "note" => "n"}},
              {"/truths/#{c.w}/tags", %{"tags" => ["x"]}},
              {"/truths",
               %{
                 "thread_id" => c.born,
                 "line" => "New.",
                 "use_when" => "U",
                 "tags" => ["x"],
                 "links" => [%{"to" => c.w, "note" => "n"}]
               }}
            ] do
          conn = agent_post(path, body)
          assert {422, "withheld"} = refused(conn), path
          refute words?(conn.resp_body)
        end

        replace =
          agent_post("/truths", %{
            "thread_id" => c.born,
            "line" => "Its correction.",
            "use_when" => "U",
            "tags" => ["x"],
            "replaces" => c.w
          })

        if unquote(state) == "disputed" do
          assert ok!(replace)["truth"]["replaces"] == c.w
        else
          assert {422, "withheld"} = refused(replace)
        end
      end

      test "is word-less on the agent's thread reads and inbox, but in its own correction thread",
           c do
        born = agent_get("/threads/#{c.born}") |> ok!()
        line = Enum.find(born["messages"], &(&1["truth"]["id"] == c.w))
        assert line["truth"] == %{"id" => c.w, "line" => nil, "state" => unquote(state)}
        assert line["text"] =~ "withheld"

        for path <- ["/threads/#{c.born}", "/threads/#{c.citing}", "/inbox?after=0", "/threads"] do
          for token <- [token(), c.builder] do
            conn = agent_get(path, token)
            assert conn.status == 200
            refute words?(conn.resp_body), path
          end
        end

        if c.correction do
          read = agent_get("/threads/#{c.correction}") |> ok!()
          assert read["correction"]["truth"]["id"] == c.w
          assert read["correction"]["truth"]["line"] == @line
          assert read["correction"]["truth"]["disputed"] == true
        end
      end

      test "a walk of every agent route: no answer carries its words, but its correction thread's",
           c do
        ids =
          Enum.reject([c.w, c.live, c.born, c.citing, c.correction, c.successor, 1], &is_nil/1)

        gets =
          for r <- Workshop.TestRouter.__routes__(),
              String.starts_with?(r.path, "/papi/workshop/agent"),
              r.verb == :get,
              id <- if(String.contains?(r.path, ":id"), do: ids, else: [nil]) do
            path =
              r.path
              |> String.replace_prefix("/papi/workshop/agent", "")
              |> String.replace(":id", to_string(id))

            path <>
              cond do
                path == "/truths/search" -> "?q=zebra+quokka"
                path == "/inbox" -> "?after=0"
                true -> ""
              end
          end

        assert "/brief" in gets
        assert "/truths/#{c.w}" in gets

        for path <- gets, token <- [token(), c.builder] do
          conn = agent_get(path, token)

          if path == "/threads/#{c.correction}" do
            assert conn.status == 200
          else
            refute words?(conn.resp_body), "GET #{path} carried a withheld truth's words"
          end
        end

        # And every agent write that names it answers without its words.
        for {path, body} <- [
              {"/truths/#{c.w}/links", %{"to" => c.live, "note" => "n"}},
              {"/truths/#{c.w}/unlink", %{"to" => c.live}},
              {"/truths/#{c.w}/retire", %{"thread_id" => c.born, "reason" => "r"}},
              {"/truths/#{c.w}/dispute", %{"reason" => "r"}}
            ] do
          conn = agent_post(path, body)
          refute words?(conn.resp_body), "POST #{path} carried a withheld truth's words"
        end
      end
    end
  end

  test "kept again, it is back in each" do
    c = setup_subject("disputed")
    person_post(c.owner, "/truths/#{c.w}/keep") |> ok!()

    brief = agent_get("/brief") |> ok!()
    assert Enum.any?(brief["pinned"], &(&1["id"] == c.w))
    assert brief["withheld_pinned"] == []

    assert agent_get("/truths/search?q=zebra+quokka")
           |> ok!()
           |> Map.fetch!("truths")
           |> Enum.map(& &1["id"]) == [c.w]

    assert agent_get("/truths/#{c.w}") |> ok!() |> get_in(["truth", "line"]) == @line

    assert agent_get("/truths/#{c.live}")
           |> ok!()
           |> Map.fetch!("links_out")
           |> hd()
           |> Map.fetch!("line") ==
             @line

    line =
      agent_get("/threads/#{c.born}")
      |> ok!()
      |> Map.fetch!("messages")
      |> Enum.find(&(&1["truth"]["id"] == c.w))

    assert line["truth"]["line"] == @line
    assert line["text"] == "Saved: " <> @line

    agent_post("/messages", %{"thread_id" => c.born, "text" => "x", "cites" => [c.w]}) |> ok!()
  end
end
