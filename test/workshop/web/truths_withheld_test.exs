defmodule Workshop.Web.TruthsWithheldTest do
  @moduledoc """
  Read-time enforcement (docs/workshop.md, "Truths", "Read-time
  enforcement"): for each of disputed, retired and replaced, a truth that
  was pinned, tagged, linked from a live truth and cited reaches no agent
  read: not `brief`, search, the list, a truth (410), a pointer, a
  citation, a pointer's end, a replacement (but disputed), a thread or the
  inbox, but its own correction thread. Kept again, it is back in each.

  The matcher is strict: any run of three words of the withheld truth's
  line, use-when or body, in any agent-visible string (titles included),
  is a leak. And a walk of every agent route: no answer leaks, and every
  truth an answer carries says who wrote it.
  """
  use Workshop.ConnCase, async: false

  import Workshop.TruthFixtures

  @line "Zebra quokka lantern marmot stands here."
  @use_when "Whenever narwhal pelican ostrich matters."
  @body "Iguana walrus mongoose body words."

  # A builder's words no other agent may read: a flag's reason, and a
  # pointer's note from another builder.
  @flag_reason "Kumquat persimmon tamarind flag reason."
  @other_note "Lychee rambutan durian note."

  defp words(text),
    do: text |> String.downcase() |> String.split(~r/[^a-z0-9]+/, trim: true)

  defp runs(text), do: text |> words() |> Enum.chunk_every(3, 1, :discard)

  @doc false
  def leaks?(text, phrases \\ [@line, @use_when, @body]) do
    seen = text |> words() |> Enum.chunk_every(3, 1, :discard) |> MapSet.new()
    Enum.any?(Enum.flat_map(phrases, &runs/1), &MapSet.member?(seen, &1))
  end

  # Every truth-shaped object an agent answer carries says who wrote it:
  # a map with a truth's `line` has `author`; a pointer (`note`) has `by`.
  defp attributed?(%{} = map) do
    own =
      cond do
        Map.has_key?(map, "note") and Map.has_key?(map, "to") ->
          true

        Map.has_key?(map, "note") and
            (Map.has_key?(map, "withheld") or Map.has_key?(map, "use_when")) ->
          Map.has_key?(map, "by")

        Map.has_key?(map, "line") ->
          Map.has_key?(map, "author")

        Map.has_key?(map, "ended_at_ms") ->
          Map.has_key?(map, "author")

        true ->
          true
      end

    own and Enum.all?(Map.values(map), &attributed?/1)
  end

  defp attributed?(list) when is_list(list), do: Enum.all?(list, &attributed?/1)
  defp attributed?(_), do: true

  defp agent_mint(person) do
    user = account("member")
    Repo.query!("UPDATE users SET name = $2 WHERE id = $1::text::uuid", [user.id, person])
    {:ok, %{token: token}} = Workshop.Agents.mint(person, true)
    token
  end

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

    # Ed's agent flags the neighbour; Fo's agent points at it from its own.
    agent_post("/truths/#{live["id"]}/dispute", %{"reason" => @flag_reason}, builder) |> ok!()
    fo = agent_mint("Fo")
    fos = thread(fo, "Fo's")

    save(
      fos,
      %{"line" => "Fo's own.", "links" => [%{"to" => live["id"], "note" => @other_note}]},
      fo
    )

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

  test "the matcher sees any three-word run, in any case and punctuation" do
    assert leaks?("x LANTERN, marmot; stands y")
    assert leaks?("wrong-zebra-quokka-lantern")
    refute leaks?("zebra quokka")
    refute leaks?("wrong-41")
  end

  for state <- ~w(disputed retired replaced) do
    describe "a #{state} truth" do
      setup do
        setup_subject(unquote(state))
      end

      test "is not in brief: not pinned, nowhere in the index; named by id only while disputed",
           c do
        conn = agent_get("/brief")
        brief = ok!(conn)
        refute leaks?(conn.resp_body)
        refute Enum.any?(brief["pinned"], &(&1["id"] == c.w))
        refute Enum.any?(brief["index"]["truths"], &(&1["id"] == c.w))
        refute Enum.any?(brief["unreviewed"]["truths"], &(&1["id"] == c.w))
        assert brief["withheld_pinned"] == if(unquote(state) == "disputed", do: [c.w], else: [])
        assert Enum.any?(brief["index"]["truths"], &(&1["id"] == c.live))
      end

      test "is not found by search for its exact words, nor in the list", c do
        for q <- [@line, "zebra quokka", "iguana walrus"] do
          conn = agent_get("/truths/search?q=" <> URI.encode_www_form(q))
          refute Enum.any?(ok!(conn)["truths"], &(&1["id"] == c.w))
          refute leaks?(conn.resp_body)
        end

        conn = agent_get("/truths?tag=zq")
        refute Enum.any?(ok!(conn)["truths"], &(&1["id"] == c.w))
        refute leaks?(conn.resp_body)
      end

      test "is 410 at GET truths/:id, by id, state and successor alone", c do
        conn = agent_get("/truths/#{c.w}")
        assert {410, "withheld"} = refused(conn)
        refute leaks?(conn.resp_body)

        assert Jason.decode!(conn.resp_body)["error"]["truths"] == [
                 %{"id" => c.w, "state" => unquote(state), "replaced_by" => c.successor}
               ]
      end

      test "is a word-less pointer from a live truth", c do
        conn = agent_get("/truths/#{c.live}")
        refute leaks?(conn.resp_body)

        assert [%{"id" => w, "withheld" => true, "by" => %{"kind" => "deployer"}}] =
                 ok!(conn)["links_out"]

        assert w == c.w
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
          refute leaks?(conn.resp_body)
        end

        replace =
          agent_post("/truths", %{
            "thread_id" => c.born,
            "line" => "Its correction.",
            "use_when" => "U",
            "tags" => ["x"],
            "replaces" => c.w
          })

        if unquote(state) == "disputed",
          do: assert(ok!(replace)["truth"]["replaces"] == c.w),
          else: assert({422, "withheld"} = refused(replace))
      end

      test "is word-less on the agent's thread reads and inbox, but in its own correction thread",
           c do
        born = agent_get("/threads/#{c.born}") |> ok!()
        line = Enum.find(born["messages"], &(&1["truth"]["id"] == c.w))

        assert %{"id" => _, "line" => nil, "state" => unquote(state), "author" => _} =
                 line["truth"]

        assert line["text"] =~ "withheld"

        for path <- ["/threads/#{c.born}", "/threads/#{c.citing}", "/inbox?after=0", "/threads"],
            token <- [token(), c.builder] do
          conn = agent_get(path, token)
          assert conn.status == 200
          refute leaks?(conn.resp_body), path
        end

        if c.correction do
          read = agent_get("/threads/#{c.correction}") |> ok!()
          assert read["thread"]["title"] == "wrong-#{c.w}"
          assert read["correction"]["truth"]["line"] == @line
          assert read["correction"]["truth"]["disputed"] == true
        end
      end

      test "a walk of every agent route: nothing leaks (but its correction thread), all attributed",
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
                path == "/truths/search" -> "?q=zebra+quokka+lantern"
                path == "/inbox" -> "?after=0"
                true -> ""
              end
          end

        assert "/brief" in gets
        assert "/truths/#{c.w}" in gets

        for path <- gets, token <- [token(), c.builder] do
          conn = agent_get(path, token)

          if path != "/threads/#{c.correction}",
            do: refute(leaks?(conn.resp_body), "GET #{path} leaked a withheld truth's words")

          refute leaks?(conn.resp_body, [@flag_reason, @other_note]),
                 "GET #{path} leaked a builder's flag reason or another builder's note"

          case Jason.decode(conn.resp_body) do
            {:ok, json} ->
              assert attributed?(json), "GET #{path} carried a truth without its author"

            _ ->
              :ok
          end
        end

        for {path, body} <- [
              {"/truths/#{c.w}/links", %{"to" => c.live, "note" => "n"}},
              {"/truths/#{c.w}/unlink", %{"to" => c.live}},
              {"/truths/#{c.w}/retire", %{"thread_id" => c.born, "reason" => "r"}},
              {"/truths/#{c.w}/dispute", %{"reason" => "r"}},
              {"/truths/#{c.w}/dismiss", %{}}
            ],
            token <- [token(), c.builder] do
          conn = agent_post(path, body, token)
          refute leaks?(conn.resp_body), "POST #{path} leaked a withheld truth's words"
          refute leaks?(conn.resp_body, [@flag_reason, @other_note])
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
           |> Enum.map(& &1["id"]) ==
             [c.w]

    assert agent_get("/truths/#{c.w}") |> ok!() |> get_in(["truth", "line"]) == @line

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
