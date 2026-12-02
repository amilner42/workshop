defmodule Workshop.Web.AgentsTest do
  @moduledoc """
  Several agents (docs/workshop.md, "Agents"; docs/agent.md): the deployer
  (the configured token) and builders minted for a person.

  - every agent door against no token, a wrong one, a revoked one, a
    builder's and the deployer's: the first three are the unknown answer,
    a builder is refused (403) wherever its kind may not go or the thread
    is not its own, the deployer does everything it did before;
  - inbox isolation: a builder hears only the people in the threads it
    owns, never a card's answer; the deployer never hears a builder's
    thread's ordinary lines, but hears every answer and every handover;
    asides reach neither;
  - who owns a thread: a person with a builder starts threads it owns, one
    without starts the deployer's; an agent's own new thread is its own;
    threads made before a mint stay the deployer's; a revoked builder's,
    or one whose person lost the role, are the deployer's at once;
  - the handover line, on both wires; names on the people's wire;
  - minting and revoking: a dry run writes nothing, the token is shown once
    and stored only as its sha256, the refusals say why.
  """
  use Workshop.ConnCase, async: false

  import ExUnit.CaptureIO

  alias Workshop.Agents

  @sha String.duplicate("c3", 20)

  # A route's private map, as the router matches it (`__routes__` leaves
  # it out): its path with each parameter as "1".
  defp route_private(r) do
    path =
      r.path
      |> String.split("/", trim: true)
      |> Enum.map(&if(String.starts_with?(&1, ":"), do: "1", else: &1))

    verb = r.verb |> to_string() |> String.upcase()

    {_meta, {private, _assigns}, _pipes, _plug} =
      Workshop.TestRouter.__match_route__(verb, path, "localhost")

    private
  end

  defp unknown?(fun), do: match?({:unknown, 404}, unknown_answer(fun))

  # A builder for the person, who is first called `person` (each test runs
  # in its own transaction): its name is derived, "<person>'s agent".
  defp mint(user, person) do
    Repo.query!("UPDATE users SET name = $2 WHERE id = $1::text::uuid", [user.id, person])
    {:ok, %{token: token, id: id, name: name}} = Agents.mint(person, true)
    assert name == person <> "'s agent"
    # The threads this person starts are its (not only while it is online).
    Workshop.Store.put_route_pref(user.id, "mine")
    %{token: token, id: id, name: name}
  end

  defp people_post(user, path, body) do
    user |> signed_in() |> post("/papi/workshop" <> path, body) |> json_response(200)
  end

  defp inbox(token, after_id) do
    agent(guest(), token)
    |> get("/papi/workshop/agent/inbox?after=#{after_id}")
    |> json_response(200)
  end

  defp lines(token, after_id), do: inbox(token, after_id)["messages"]

  defp call(token, method, path, body) do
    conn = if token, do: agent(guest(), token), else: guest()

    case method do
      :get -> get(conn, path)
      :post -> post(conn, path, body)
      :put -> put(conn, path, body)
    end
  end

  # What a door answered: {:unknown, 404} for the unknown answer, else the
  # status and the error's code when there is one.
  defp answer(token, method, path, body) do
    case unknown_answer(fn -> call(token, method, path, body) end) do
      {:unknown, 404} ->
        :unknown

      conn ->
        code =
          case Jason.decode(conn.resp_body) do
            {:ok, %{"error" => %{"code" => code}}} -> code
            _ -> nil
          end

        {conn.status, code}
    end
  end

  describe "the doors, for every kind of caller" do
    setup do
      owner = account("owner")
      member = account("member")
      builder = mint(member, "Bo")
      gone = account("member")
      revoked = mint(gone, "Cy")
      {:ok, _} = Agents.revoke("Cy", true)

      mine =
        people_post(member, "/threads", %{"text" => "Make it bigger", "images" => [png_upload()]})

      theirs =
        people_post(owner, "/threads", %{"text" => "The menu", "images" => [png_upload()]})

      [%{"id" => my_file}] = mine["message"]["images"]
      [%{"id" => their_file}] = theirs["message"]["images"]
      tb = mine["thread"]["id"]
      td = theirs["thread"]["id"]
      c = card(td, "deploy-#{@sha}")

      %{
        owner: owner,
        member: member,
        builder: builder,
        revoked: revoked,
        tb: tb,
        td: td,
        my_file: my_file,
        their_file: their_file,
        card: c
      }
    end

    test "each door: no, wrong and revoked tokens are unknown; a builder is refused what is not its own",
         c do
      %{tb: tb, td: td, card: card} = c
      text = fn id -> %{"thread_id" => id, "text" => "On it."} end
      status = fn id -> %{"thread_id" => id, "state" => "building", "text" => "x"} end
      handover = fn id -> %{"thread_id" => id, "ref" => "pr-4@#{@sha}", "text" => "Done."} end
      release = %{"version" => "v9", "sha" => @sha, "text" => "Shipped."}
      new_card = %{"thread_id" => td, "title" => "Ship", "body" => "b", "ref" => "deploy-x1"}

      # {method, path, body, the builder's answer, the deployer's answer}
      doors = [
        {:get, "whoami", nil, {200, nil}, {200, nil}},
        {:get, "inbox?after=0", nil, {200, nil}, {200, nil}},
        {:get, "threads", nil, {200, nil}, {200, nil}},
        {:get, "threads/#{tb}", nil, {200, nil}, {200, nil}},
        {:get, "threads/#{td}", nil, {200, nil}, {200, nil}},
        {:post, "messages", text.(tb), {200, nil}, {200, nil}},
        {:post, "messages", text.(td), {403, "not_your_thread"}, {200, nil}},
        {:post, "messages", %{"title" => "Mine", "text" => "Hi"}, {200, nil}, {200, nil}},
        {:put, "status", status.(tb), {200, nil}, {200, nil}},
        {:put, "status", status.(td), {403, "not_your_thread"}, {200, nil}},
        {:post, "threads/#{tb}/title", %{"title" => "bigger-levels"}, {200, nil}, {200, nil}},
        {:post, "threads/#{td}/title", %{"title" => "the-menu"}, {403, "not_your_thread"},
         {200, nil}},
        {:get, "files/#{c.my_file}", nil, {200, nil}, {200, nil}},
        {:get, "files/#{c.their_file}", nil, {403, "not_your_thread"}, {200, nil}},
        {:post, "handover", handover.(tb), {200, nil}, {403, "builder_only"}},
        {:post, "handover", handover.(td), {403, "not_your_thread"}, {403, "builder_only"}},
        {:post, "approvals", new_card, {403, "deployer_only"}, {200, nil}},
        {:get, "approvals/#{card.id}", nil, {403, "deployer_only"}, {200, nil}},
        {:post, "approvals/#{card.id}/spend", %{}, {403, "deployer_only"}, {409, "not_approved"}},
        {:post, "approvals/#{card.id}/withdraw", %{}, {403, "deployer_only"}, {200, nil}},
        {:get, "releases", nil, {200, nil}, {200, nil}},
        {:post, "releases", release, {403, "deployer_only"}, {200, nil}}
      ]

      for {method, path, body, as_builder, _as_deployer} <- doors do
        full = "/papi/workshop/agent/" <> path
        assert answer(nil, method, full, body) == :unknown, "no token: #{path}"
        assert answer("wrong", method, full, body) == :unknown, "wrong token: #{path}"

        assert answer(c.revoked.token, method, full, body) == :unknown,
               "revoked token: #{path}"

        assert answer(c.builder.token, method, full, body) == as_builder, "builder: #{path}"
      end

      # Nothing the builder was refused happened: the card still waits,
      # no release, nothing of the builder's in the deployer's thread.
      assert Workshop.Store.message(card.id).card.state == "pending"
      assert Workshop.Store.releases(nil, 5) == []

      refute Enum.any?(Workshop.Store.messages(td, 0, 50), &(&1.agent != nil))

      for {method, path, body, _as_builder, as_deployer} <- doors do
        full = "/papi/workshop/agent/" <> path
        assert answer(token(), method, full, body) == as_deployer, "deployer: #{path}"
      end
    end

    test "the 403s say what to do, and never come before the token is good", c do
      conn =
        agent(guest(), c.builder.token)
        |> post("/papi/workshop/agent/approvals/#{c.card.id}/spend", %{})

      assert %{"error" => %{"code" => "deployer_only", "message" => message}} =
               json_response(conn, 403)

      assert message =~ "Only the deploying agent"
      assert message =~ "hands its work over"

      assert unknown?(fn ->
               agent(guest(), Agents.new_token())
               |> post("/papi/workshop/agent/approvals/#{c.card.id}/spend", %{})
             end)
    end

    test "a builder's card is refused at the door, before its body is read", c do
      # A body the reader would refuse as 400 if it were read.
      conn =
        agent(guest(), c.builder.token)
        |> put_req_header("content-type", "multipart/form-data; boundary=nope")
        |> post("/papi/workshop/agent/approvals", "not multipart at all")

      assert json_response(conn, 403)["error"]["code"] == "deployer_only"
      assert none_held()
    end

    test "a builder whose person loses the role, or with the API closed, is the unknown answer",
         c do
      whoami = fn -> get(agent(guest(), c.builder.token), "/papi/workshop/agent/whoami") end
      assert json_response(whoami.(), 200)["agent"]["kind"] == "builder"

      {:ok, _} = Workshop.Roles.revoke("Bo", true)
      assert unknown?(whoami)
      {:ok, _} = Workshop.Roles.grant("Bo", "member", true)
      assert json_response(whoami.(), 200)["agent"]["name"] == "Bo's agent"

      System.put_env("WORKSHOP_AGENT_TOKEN", "short")
      assert unknown?(whoami)
      System.delete_env("WORKSHOP_AGENT_TOKEN")
      assert unknown?(whoami)
    end

    test "whoami names the agent and whom it works for", c do
      assert %{
               "agent" => %{"id" => id, "name" => "Bo's agent", "kind" => "builder"},
               "works_for" => works_for
             } =
               json_response(
                 get(agent(guest(), c.builder.token), "/papi/workshop/agent/whoami"),
                 200
               )

      assert id == c.builder.id
      assert works_for == "Bo"

      assert %{
               "agent" => %{"id" => nil, "name" => "Agent", "kind" => "deployer"},
               "works_for" => nil
             } = json_response(get(agent(), "/papi/workshop/agent/whoami"), 200)
    end

    test "each builder has its own minute; the deployer's is untouched by it", c do
      for _ <- 1..240,
          do: Workshop.Limiter.allow([{"workshop_agent:builder:#{c.builder.id}:minute", 240, 60}])

      limited = get(agent(guest(), c.builder.token), "/papi/workshop/agent/threads")
      assert json_response(limited, 429)["error"]["code"] == "rate_limited"
      assert json_response(get(agent(), "/papi/workshop/agent/threads"), 200)
    end
  end

  describe "the inbox" do
    test "a builder hears only its own threads' people; the deployer the rest, answers and handovers" do
      owner = account("owner")
      member = account("member")
      start = Workshop.Store.latest_id()
      b = mint(member, "Bo")

      mine = people_post(member, "/threads", %{"text" => "Make the level bigger"})
      tb = mine["thread"]["id"]
      assert mine["thread"]["agent"] == %{"id" => b.id, "name" => "Bo's agent", "online" => false}

      theirs = people_post(owner, "/threads", %{"text" => "Fix the menu"})
      td = theirs["thread"]["id"]
      assert theirs["thread"]["agent"] == nil

      # The owner in the builder's thread: the builder's to hear.
      people_post(owner, "/threads/#{tb}/messages", %{"text" => "And blue"})
      # An aside in the builder's thread: nobody's.
      people_post(owner, "/threads/#{tb}/messages", %{"text" => "@Bo psst"})

      assert Enum.map(lines(b.token, start), & &1["text"]) == [
               "Make the level bigger",
               "And blue"
             ]

      assert Enum.map(lines(token(), start), & &1["text"]) == ["Fix the menu"]

      # The deployer may write and post a card in the builder's thread; the
      # owner's answer is the deployer's line, never the builder's.
      card =
        agent()
        |> post("/papi/workshop/agent/approvals", %{
          "thread_id" => tb,
          "title" => "Merge",
          "body" => "pr-4",
          "ref" => "merge-#{@sha}"
        })
        |> json_response(200)

      card_id = card["message"]["id"]

      owner
      |> signed_in()
      |> post("/papi/workshop/messages/#{card_id}/answer", %{"answer" => "approve"})
      |> json_response(200)

      after_answer = lines(token(), start)
      assert [_, %{"kind" => "answer", "thread_id" => ^tb}] = after_answer
      refute Enum.any?(lines(b.token, start), &(&1["kind"] == "answer"))

      # The builder hands over: the deployer's line, not its own.
      handed =
        agent(guest(), b.token)
        |> post("/papi/workshop/agent/handover", %{
          "thread_id" => tb,
          "ref" => "pr-4@#{@sha}",
          "text" => "Ready for review."
        })
        |> json_response(200)

      assert handed["message"]["kind"] == "handover"

      assert %{
               "kind" => "handover",
               "thread_id" => ^tb,
               "author" => "agent",
               "name" => "Bo's agent",
               "ref" => "pr-4@" <> _,
               "text" => "Ready for review.",
               "agent" => %{"id" => bid, "name" => "Bo's agent", "kind" => "builder"}
             } = List.last(lines(token(), start))

      assert bid == b.id
      refute Enum.any?(lines(b.token, start), &(&1["kind"] == "handover"))
      refute Enum.any?(lines(b.token, start), &(&1["thread_id"] == td))

      # The thread stays the builder's: the next words are its.
      people_post(member, "/threads/#{tb}/messages", %{"text" => "Thanks"})
      assert List.last(lines(b.token, start))["text"] == "Thanks"
      refute Enum.any?(lines(token(), start), &(&1["text"] == "Thanks"))
    end

    test "a builder's long poll wakes for others' words but answers only its own" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Bo")
      start = Workshop.Store.latest_id()

      task =
        Task.async(fn ->
          agent(guest(), b.token)
          |> get("/papi/workshop/agent/inbox?after=#{start}&wait=2")
          |> json_response(200)
        end)

      Process.sleep(200)
      people_post(owner, "/threads", %{"text" => "Not yours"})
      said = Task.await(task, 10_000)
      assert said["messages"] == []
      assert said["cursor"] == start
    end
  end

  describe "who owns a thread" do
    test "before the mint, the deployer's; after, the builder's; revoked, the deployer's again" do
      member = account("member")
      start = Workshop.Store.latest_id()

      before = people_post(member, "/threads", %{"text" => "Before"})
      b = mint(member, "Bo")
      after_mint = people_post(member, "/threads", %{"text" => "After"})

      assert before["thread"]["agent"] == nil
      assert after_mint["thread"]["agent"]["id"] == b.id

      # The thread made before the mint stays the deployer's.
      people_post(member, "/threads/#{before["thread"]["id"]}/messages", %{
        "text" => "Still yours"
      })

      assert "Still yours" in Enum.map(lines(token(), start), & &1["text"])
      refute "Still yours" in Enum.map(lines(b.token, start), & &1["text"])

      {:ok, %{threads: 1}} = Agents.revoke("Bo", true)
      tb = after_mint["thread"]["id"]

      shown = agent() |> get("/papi/workshop/agent/threads/#{tb}") |> json_response(200)
      assert shown["thread"]["agent"] == nil

      people_post(member, "/threads/#{tb}/messages", %{"text" => "Anyone?"})
      assert List.last(lines(token(), start))["text"] == "Anyone?"

      # And the person's next thread is the deployer's.
      assert people_post(member, "/threads", %{"text" => "Next"})["thread"]["agent"] == nil
    end

    test "an agent's own new thread is its own; the deployer's is the deployer's" do
      member = account("member")
      b = mint(member, "Bo")

      by_builder =
        agent(guest(), b.token)
        |> post("/papi/workshop/agent/messages", %{"title" => "Idea", "text" => "A sketch"})
        |> json_response(200)

      assert by_builder["thread"]["agent"] == %{
               "id" => b.id,
               "name" => "Bo's agent",
               "online" => false
             }

      by_deployer =
        agent()
        |> post("/papi/workshop/agent/messages", %{"title" => "News", "text" => "Shipped"})
        |> json_response(200)

      assert by_deployer["thread"]["agent"] == nil
    end
  end

  describe "the people's wire" do
    test "each agent's messages carry its name; the handover is a line of its own" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Bo")
      tb = people_post(member, "/threads", %{"text" => "Bigger"})["thread"]["id"]

      agent(guest(), b.token)
      |> post("/papi/workshop/agent/messages", %{"thread_id" => tb, "text" => "On it."})
      |> json_response(200)

      agent()
      |> post("/papi/workshop/agent/messages", %{"thread_id" => tb, "text" => "Reviewing."})
      |> json_response(200)

      agent(guest(), b.token)
      |> post("/papi/workshop/agent/handover", %{
        "thread_id" => tb,
        "ref" => "pr-7@#{@sha}",
        "text" => "Over to you."
      })
      |> json_response(200)

      page = owner |> signed_in() |> get("/papi/workshop/threads/#{tb}") |> json_response(200)
      assert page["thread"]["agent"] == %{"id" => b.id, "name" => "Bo's agent", "online" => false}

      [_, mine, deployer, handover] = page["messages"]

      assert mine["author"] == %{
               "kind" => "agent",
               "id" => nil,
               "name" => "Bo's agent",
               "role" => nil,
               "agent_id" => b.id
             }

      assert deployer["author"]["name"] == "Agent"
      assert deployer["author"]["agent_id"] == nil
      assert handover["kind"] == "handover"
      assert handover["handover_ref"] == "pr-7@#{@sha}"
      assert handover["body"] == "Over to you."
      assert handover["author"]["name"] == "Bo's agent"

      # The list says who owns it; the handover is no preview and no unread.
      list = owner |> signed_in() |> get("/papi/workshop") |> json_response(200)
      row = Enum.find(list["threads"], &(&1["id"] == tb))
      assert row["agent"] == %{"id" => b.id, "name" => "Bo's agent", "online" => false}
      assert row["preview"]["name"] == "Agent"
      assert row["preview"]["text"] == "Reviewing."
    end

    test "a handover is refused without a good ref or words" do
      member = account("member")
      b = mint(member, "Bo")
      tb = people_post(member, "/threads", %{"text" => "Bigger"})["thread"]["id"]
      hand = fn body -> post(agent(guest(), b.token), "/papi/workshop/agent/handover", body) end

      assert json_response(hand.(%{"thread_id" => tb, "ref" => "a b", "text" => "x"}), 422)
      assert json_response(hand.(%{"thread_id" => tb, "ref" => "", "text" => "x"}), 422)

      assert json_response(
               hand.(%{"thread_id" => tb, "ref" => String.duplicate("a", 121), "text" => "x"}),
               422
             )

      assert json_response(hand.(%{"thread_id" => tb, "ref" => "pr-1", "text" => " "}), 422)
      assert json_response(hand.(%{"thread_id" => "#{tb}", "ref" => "pr-1", "text" => "x"}), 422)
      assert json_response(hand.(%{"thread_id" => 999_999, "ref" => "pr-1", "text" => "x"}), 404)
    end
  end

  describe "a builder reads no approval facts" do
    test "in a thread: a card is its title and body, no approval, no state; an answer is left out" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Bo")
      tb = people_post(member, "/threads", %{"text" => "Bigger"})["thread"]["id"]
      c = card(tb, "merge-#{@sha}", "Merge #4")

      owner
      |> signed_in()
      |> post("/papi/workshop/messages/#{c.id}/answer", %{"answer" => "approve"})
      |> json_response(200)

      read = fn token ->
        agent(guest(), token) |> get("/papi/workshop/agent/threads/#{tb}") |> json_response(200)
      end

      as_builder = read.(b.token)
      kinds = Enum.map(as_builder["messages"], & &1["kind"])
      assert kinds == ["text", "approval"]
      card_line = Enum.find(as_builder["messages"], &(&1["kind"] == "approval"))
      assert card_line["approval"] == nil
      assert card_line["text"] == "Merge #4\n\nx"
      refute Jason.encode!(as_builder) =~ "approved"
      refute Jason.encode!(as_builder) =~ "Ship it"

      # The deployer's read is as it was: the card's facts and the answer.
      as_deployer = read.(token())
      assert Enum.map(as_deployer["messages"], & &1["kind"]) == ["text", "approval", "answer"]

      assert Enum.find(as_deployer["messages"], &(&1["kind"] == "approval"))["approval"]["state"] ==
               "approved"
    end

    test "in the list: no pins, no pending flag, no card state, no answer as a preview" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Bo")
      waiting = people_post(owner, "/threads", %{"text" => "Ship?"})["thread"]["id"]
      card(waiting, "deploy-#{@sha}")
      answered = people_post(owner, "/threads", %{"text" => "Merge?"})["thread"]["id"]
      c = card(answered, "merge-#{@sha}")

      owner
      |> signed_in()
      |> post("/papi/workshop/messages/#{c.id}/answer", %{"answer" => "decline"})
      |> json_response(200)

      list = fn token ->
        agent(guest(), token) |> get("/papi/workshop/agent/threads") |> json_response(200)
      end

      rows = list.(b.token)["threads"]
      row = fn id -> Enum.find(rows, &(&1["id"] == id)) end
      assert row.(waiting)["pending_card"] == false
      assert row.(waiting)["preview"]["card"] == nil
      assert row.(answered)["preview"]["card"] == nil
      refute row.(answered)["preview"]["text"] =~ "Not yet"
      refute Jason.encode!(rows) =~ ~s("pending")
      refute Jason.encode!(rows) =~ ~s("pending_card":true)
      refute Jason.encode!(rows) =~ "declined"

      # The deployer's list pins the waiting card and says its state.
      [first | _] = drows = list.(token())["threads"]
      assert first["id"] == waiting and first["pending_card"] == true
      assert Enum.find(drows, &(&1["id"] == answered))["preview"]["card"] == "declined"
    end
  end

  describe "default deny by kind" do
    test "every agent route names the kinds it admits" do
      routes =
        for r <- Workshop.TestRouter.__routes__(),
            String.starts_with?(r.path, "/papi/workshop/agent/"),
            do: r

      assert length(routes) >= 15

      for r <- routes do
        assert route_private(r)[:workshop_agent_kinds] in [:both, :builder, :deployer],
               "#{r.verb} #{r.path} names no kinds"
      end
    end

    test "an agent route marked nothing is the deployer's: a builder is refused at the door" do
      member = account("member")
      b = mint(member, "Bo")

      unmarked =
        guest()
        |> agent(b.token)
        |> Map.put(:private, %{})
        |> Workshop.Web.AgentDoor.call([])

      assert unmarked.halted and unmarked.status == 403
      assert Jason.decode!(unmarked.resp_body)["error"]["code"] == "deployer_only"

      deployer = guest() |> agent() |> Map.put(:private, %{}) |> Workshop.Web.AgentDoor.call([])
      refute deployer.halted
      assert deployer.private.workshop_agent.kind == "deployer"
    end
  end

  describe "a revoke between the check and the write" do
    setup do
      member = account("member")
      b = mint(member, "Bo")
      tb = people_post(member, "/threads", %{"text" => "Bigger"})["thread"]["id"]

      builder =
        Agents.builder_for(
          b.token,
          &Workshop.Store.agent_by_token_hash/1,
          &Plug.Crypto.secure_compare/2
        )

      # The thread is read (the door's ownership check passes on it), then
      # the builder is revoked, before the handler writes.
      Workshop.TestStore.stub(:agent_thread, fn id ->
        thread = Workshop.Store.agent_thread(id)
        Workshop.Store.revoke_agent(b.id)
        thread
      end)

      %{tb: tb, builder: builder}
    end

    defp count(tb),
      do: Repo.query!("SELECT count(*) FROM workshop_messages WHERE thread_id = $1", [tb]).rows

    test "a message, a status, a rename and a handover write nothing and answer as nobody", c do
      before = count(c.tb)
      h = Workshop.Handlers.Agent

      # Each call finds the builder active, and the stub revokes it before
      # the write; it is made active again for the next call.
      again = fn ->
        Repo.query!("UPDATE workshop_agents SET revoked_at = NULL WHERE id = $1", [c.builder.id])
      end

      assert {:error, {:not_found, _}} =
               h.post_json(c.builder, %{"thread_id" => c.tb, "text" => "late"}, [], 0)

      again.()

      assert {:error, {:not_found, _}} =
               h.handover_json(
                 c.builder,
                 %{"thread_id" => c.tb, "ref" => "pr-1", "text" => "late"},
                 0
               )

      again.()

      assert {:error, {:not_found, _}} =
               h.status_json(
                 c.builder,
                 %{"thread_id" => c.tb, "state" => "building", "text" => "x"},
                 0
               )

      again.()

      assert {:error, {:not_found, _}} =
               h.rename_json(c.builder, "#{c.tb}", %{"title" => "late-name"}, 0)

      assert count(c.tb) == before
      assert Workshop.Store.thread(c.tb).status == nil
      refute Workshop.Store.thread(c.tb).title == "late-name"
    end

    test "a new thread is not made for a builder revoked before it is written", c do
      Repo.query!("UPDATE workshop_agents SET revoked_at = now() WHERE id = $1", [c.builder.id])
      assert Workshop.Store.create_thread("Late", nil, false, c.builder.id) == nil
    end
  end

  describe "the door's order" do
    test "past its address's minute a minted-shape token is never looked up, and is told 404" do
      Workshop.TestStore.strict()
      eq = &Plug.Crypto.secure_compare/2
      secret = String.duplicate("k", 32)
      for _ <- 1..240, do: Workshop.Limiter.allow([{"workshop_agent:src:minute", 240, 60}])

      # Strict: any lookup would raise.
      assert {:error, {:not_found, _}} =
               Workshop.Handlers.Agent.admit(secret, "Bearer " <> Agents.new_token(), "src", eq)
    end

    test "within the minute it is looked up, and an unknown one is told 404" do
      eq = &Plug.Crypto.secure_compare/2
      secret = String.duplicate("k", 32)
      me = self()

      Workshop.TestStore.stub(:agent_by_token_hash, fn h ->
        send(me, :looked_up)
        Workshop.Store.agent_by_token_hash(h)
      end)

      assert {:error, {:not_found, _}} =
               Workshop.Handlers.Agent.admit(secret, "Bearer " <> Agents.new_token(), "src2", eq)

      assert_received :looked_up
    end
  end

  describe "a status says who set it" do
    test "a builder's is its; the deployer's is nobody's" do
      member = account("member")
      b = mint(member, "Bo")
      tb = people_post(member, "/threads", %{"text" => "Bigger"})["thread"]["id"]

      set = fn token ->
        put(agent(guest(), token), "/papi/workshop/agent/status", %{
          "thread_id" => tb,
          "state" => "building",
          "text" => "x"
        })
      end

      shown = fn ->
        (member
         |> signed_in()
         |> get("/papi/workshop/threads/#{tb}")
         |> json_response(200))["thread"]["status"]
      end

      assert json_response(set.(b.token), 200)["status"]["agent"] == %{
               "id" => b.id,
               "name" => "Bo's agent"
             }

      assert shown.()["agent"] == %{"id" => b.id, "name" => "Bo's agent"}

      json_response(set.(token()), 200)
      assert shown.()["agent"] == nil
    end
  end

  describe "work in hand keeps the status's rules" do
    test "a builder queues and clears only in its own thread, and its queued is its" do
      member = account("member")
      owner = account("owner")
      b = mint(member, "Bo")
      tb = people_post(member, "/threads", %{"text" => "Bigger"})["thread"]["id"]
      td = people_post(owner, "/threads", %{"text" => "Menu"})["thread"]["id"]

      set = fn thread, state ->
        put(agent(guest(), b.token), "/papi/workshop/agent/status", %{
          "thread_id" => thread,
          "state" => state,
          "text" => "behind the menu"
        })
      end

      said = json_response(set.(tb, "queued"), 200)["status"]
      assert said["state"] == "queued"
      assert said["expires_at_ms"] == nil
      assert said["agent"] == %{"id" => b.id, "name" => "Bo's agent"}

      assert set.(td, "queued").status == 403
      assert set.(td, "idle").status == 403
      assert json_response(set.(tb, "idle"), 200)["status"] == nil
    end
  end

  describe "minting and revoking" do
    test "a dry run writes nothing; the write shows the token once and keeps only its hash" do
      member = account("member")
      said = fn fun -> capture_io(fn -> send(self(), {:result, fun.()}) end) end

      dry = said.(fn -> Workshop.Release.mint_agent(member.name) end)

      assert dry =~
               "dry run: would mint a builder agent \"#{member.name}'s agent\" for #{member.name}"

      assert Workshop.Store.agents() == []
      assert_received {:result, {:ok, %{token: nil, id: nil}}}

      out = said.(fn -> Workshop.Release.mint_agent(member.name, dry_run: false) end)

      assert_received {:result, {:ok, %{token: token, id: id}}}
      assert out =~ "minted builder agent #{id} \"#{member.name}'s agent\" for #{member.name}"
      assert out =~ token
      assert Agents.minted_shape?(token)

      [[hash, kind]] =
        Repo.query!("SELECT token_hash, kind FROM workshop_agents WHERE id = $1", [id]).rows

      assert hash == :crypto.hash(:sha256, token)
      assert kind == "builder"

      # The token is in no row of the table.
      dump = Repo.query!("SELECT row_to_json(a)::text FROM workshop_agents a", []).rows
      refute inspect(dump) =~ token

      # Listing shows it, never its token.
      listed = said.(fn -> Workshop.Release.agents() end)

      assert listed =~
               "#{id} \"#{member.name}'s agent\" builder for #{member.name}: active, 0 threads"

      refute listed =~ token
    end

    test "its name is its person's username now: a rename follows, and it can pass for nobody" do
      member = account("member")
      b = mint(member, "Bo")

      whoami = fn ->
        json_response(get(agent(guest(), b.token), "/papi/workshop/agent/whoami"), 200)
      end

      assert whoami.()["agent"]["name"] == "Bo's agent"

      Repo.query!("UPDATE users SET name = 'Dee' WHERE id = $1::text::uuid", [member.id])
      assert whoami.()["agent"]["name"] == "Dee's agent"

      tb = people_post(member, "/threads", %{"text" => "Bigger"})["thread"]["id"]

      agent(guest(), b.token)
      |> post("/papi/workshop/agent/messages", %{"thread_id" => tb, "text" => "On it."})
      |> json_response(200)

      page = member |> signed_in() |> get("/papi/workshop/threads/#{tb}") |> json_response(200)
      assert page["thread"]["agent"]["name"] == "Dee's agent"
      assert List.last(page["messages"])["author"]["name"] == "Dee's agent"

      # Never the deployer's name, whatever the username: "Agent" is the
      # deployer's alone, and a builder's always ends "'s agent".
      refute whoami.()["agent"]["name"] == "Agent"
    end

    test "the refusals say why" do
      member = account("member")
      plain = account(nil)
      quiet = [say: fn _ -> :ok end]

      assert {:error, :no_role} = Agents.mint(plain.name, true)
      assert {:error, :no_such_account} = Agents.mint("nobody-here", true)
      assert {:ok, _} = Agents.mint(member.name, true)
      assert {:error, :has_agent} = Agents.mint(member.name, true)

      other = account("member")
      assert {:error, :no_agent} = Agents.revoke(other.name, true)

      assert {:ok, %{name: name}} = Workshop.Release.revoke_agent(member.name, quiet)
      assert name == member.name <> "'s agent"

      # A dry run revokes nothing.
      assert Workshop.Store.unrevoked_agent(member.id)

      assert {:ok, _} =
               Workshop.Release.revoke_agent(member.name, [dry_run: false] ++ quiet)

      refute Workshop.Store.unrevoked_agent(member.id)

      # Revoked, the person may have a new one.
      assert {:ok, _} = Agents.mint(member.name, true)
    end
  end
end
