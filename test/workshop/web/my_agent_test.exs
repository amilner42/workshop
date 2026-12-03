defmodule Workshop.Web.MyAgentTest do
  @moduledoc """
  "My agent" (docs/workshop.md, "My agent"):

  - every new people's door for a guest, an account with no role, a
    member, an owner and, where it names one, another person's resource;
    forgery protection on the writes;
  - the token: in the one answer that mints it (an owner's own add, a
    member's reveal), and nowhere else: no other answer, no broadcast, no
    row, no log, no bell note;
  - a member's request: an owner approves (storing no token), the member
    reveals (minted then, after re-checking the approver and the member);
    every add, request, approval, decline and removal rings the owners'
    bells;
  - a few adds and requests a day;
  - online and the routing choice, for every combination, the builder
    going offline between two threads;
  - moving a thread: who may, where to, the line in the thread and in the
    new agent's inbox, a line written before the move staying put, card
    answers still the deployer's.
  """
  use Workshop.ConnCase, async: false

  import ExUnit.CaptureLog

  alias Workshop.{Agents, Presence, Store}

  setup do
    Presence.reset()
    :ok
  end

  defp unknown?(fun), do: match?({:unknown, 404}, unknown_answer(fun))

  defp as(user, method, path, body \\ %{}) do
    conn = signed_in(user)

    case method do
      :get -> get(conn, "/papi/workshop" <> path)
      :post -> post(conn, "/papi/workshop" <> path, body)
    end
  end

  defp ok!(user, method, path, body \\ %{}),
    do: as(user, method, path, body) |> json_response(200)

  defp builder!(user) do
    {:ok, %{token: token, id: id}} = Agents.mint(user.name, true)
    %{token: token, id: id}
  end

  # The builder's loop checks in now.
  defp poll!(token) do
    agent(guest(), token) |> get("/papi/workshop/agent/inbox?after=0") |> json_response(200)
  end

  defp new_thread(user, text \\ "Bigger"),
    do: ok!(user, :post, "/threads", %{"text" => text})["thread"]

  describe "the doors, for every caller" do
    test "a guest, an account with no role and a read-only view are the unknown answer at each" do
      owner = account("owner")
      plain = account(nil)
      thread = Store.create_thread("T", owner.id)

      doors = [
        {:get, "/agents"},
        {:post, "/agents/mine"},
        {:post, "/agents/mine/revoke"},
        {:post, "/agents/requests"},
        {:post, "/agents/requests/1/approve"},
        {:post, "/agents/requests/1/decline"},
        {:post, "/agents/reveal"},
        {:post, "/agents/route"},
        {:post, "/agents/1/revoke"},
        {:post, "/threads/#{thread.id}/agent"}
      ]

      for {method, path} <- doors, who <- [:guest, :plain, :view] do
        conn =
          case who do
            :guest -> guest()
            :plain -> signed_in(plain)
            :view -> signed_in(owner, viewing: true)
          end

        assert unknown?(fn ->
                 case method do
                   :get ->
                     get(conn, "/papi/workshop" <> path)

                   :post ->
                     post(conn, "/papi/workshop" <> path, %{"route" => "main", "to" => "main"})
                 end
               end),
               "#{who} #{method} #{path}"
      end

      # A builder's token is no session: it opens none of them.
      member = account("member")
      b = builder!(member)

      assert unknown?(fn -> agent(guest(), b.token) |> get("/papi/workshop/agents") end)

      assert unknown?(fn ->
               agent(guest(), b.token) |> post("/papi/workshop/agents/mine", %{})
             end)

      assert unknown?(fn ->
               agent(guest(), b.token)
               |> post("/papi/workshop/threads/#{thread.id}/agent", %{"to" => "main"})
             end)

      assert Store.unrevoked_agent(owner.id) == nil
    end

    test "member and owner, door by door" do
      owner = account("owner")
      member = account("member")
      other = account("member")

      # The panel: both; only an owner's lists.
      assert %{
               "me" => %{"role" => "member", "agent" => nil, "route" => "auto"},
               "requests" => [],
               "agents" => []
             } =
               ok!(member, :get, "/agents")

      assert %{"me" => %{"role" => "owner"}} = ok!(owner, :get, "/agents")

      # Adding: an owner's own; a member is told it is not there.
      assert json_response(as(member, :post, "/agents/mine"), 404)
      assert %{"token" => _} = ok!(owner, :post, "/agents/mine")
      assert json_response(as(owner, :post, "/agents/mine"), 409)["error"]["code"] == "has_agent"

      # Asking: a member's; an owner adds their own instead.
      assert json_response(as(owner, :post, "/agents/requests"), 409)["error"]["code"] ==
               "owner_adds"

      %{"request" => %{"id" => rid, "state" => "pending"}} =
        ok!(member, :post, "/agents/requests")

      assert json_response(as(member, :post, "/agents/requests"), 409)["error"]["code"] ==
               "request_open"

      # Answering: an owner only; once.
      assert json_response(as(member, :post, "/agents/requests/#{rid}/approve"), 404)
      assert json_response(as(other, :post, "/agents/requests/#{rid}/decline"), 404)
      assert json_response(as(owner, :post, "/agents/requests/999999/approve"), 404)

      assert %{"request" => %{"state" => "approved"}} =
               ok!(owner, :post, "/agents/requests/#{rid}/approve")

      assert json_response(as(owner, :post, "/agents/requests/#{rid}/decline"), 409)

      # Revealing: only one's own approved request.
      assert json_response(as(other, :post, "/agents/reveal"), 409)["error"]["code"] ==
               "not_approved"

      assert %{"token" => _} = ok!(member, :post, "/agents/reveal")
      assert json_response(as(member, :post, "/agents/reveal"), 409)

      # Removing: one's own; an owner anyone's; a member nobody else's.
      their = Store.unrevoked_agent(member.id)
      assert json_response(as(other, :post, "/agents/#{their.id}/revoke"), 404)
      assert json_response(as(other, :post, "/agents/mine/revoke"), 409)
      assert Store.unrevoked_agent(member.id)
      assert ok!(owner, :post, "/agents/#{their.id}/revoke")
      refute Store.unrevoked_agent(member.id)
      assert json_response(as(owner, :post, "/agents/#{their.id}/revoke"), 404)
      assert ok!(owner, :post, "/agents/mine/revoke")
      refute Store.unrevoked_agent(owner.id)

      # The choice: anyone's own, from the three.
      assert %{"route" => "main"} = ok!(member, :post, "/agents/route", %{"route" => "main"})
      assert json_response(as(member, :post, "/agents/route", %{"route" => "theirs"}), 422)
      assert Store.route_pref(member.id) == "main"
      assert Store.route_pref(other.id) == "auto"
    end

    test "a write without the page's CSRF token is refused and changes nothing" do
      owner = account("owner")
      {conn, _token} = page(owner)

      assert json_response(post(conn, "/papi/workshop/agents/mine", %{}), 403)["error"]["code"] ==
               "csrf"

      assert Store.unrevoked_agent(owner.id) == nil

      {conn, _token} = page(owner)

      assert json_response(post(conn, "/papi/workshop/agents/route", %{"route" => "main"}), 403)
      assert Store.route_pref(owner.id) == "auto"

      {conn, token} = page(owner)

      assert conn
             |> put_req_header("x-csrf-token", token)
             |> post("/papi/workshop/agents/route", %{"route" => "main"})
             |> json_response(200)
    end
  end

  describe "the token appears once" do
    test "in the add's answer, and in no other answer, broadcast, row, log or bell note" do
      owner = account("owner")
      other = account("owner")
      Phoenix.PubSub.subscribe(Workshop.TestPubSub, "workshop:lobby")
      Phoenix.PubSub.subscribe(Workshop.TestPubSub, "workshop_reader:" <> owner.id)
      Phoenix.PubSub.subscribe(Workshop.TestPubSub, "workshop_reader:" <> other.id)
      Store.subscribe_inbox()

      {answer, log} =
        with_log([level: :debug], fn ->
          conn = as(owner, :post, "/agents/mine")
          assert get_resp_header(conn, "cache-control") == ["private, no-store"]
          json_response(conn, 200)
        end)

      token = answer["token"]
      assert Agents.minted_shape?(token)
      refute log =~ token
      assert %{"agent" => %{"name" => name}} = answer
      assert name == owner.name <> "'s agent"

      # Nothing broadcast carries it.
      heard = collect([])
      assert heard != []
      refute inspect(heard) =~ token

      # No other answer, of either owner's.
      for who <- [owner, other],
          path <- ["/agents", "/bell", "", "/releases"] do
        refute (who |> as(:get, path)).resp_body =~ token
      end

      # No row of any table.
      dump =
        for t <-
              ~w(workshop_agents workshop_agent_events workshop_agent_requests workshop_presence),
            do: Repo.query!("SELECT row_to_json(x)::text FROM #{t} x", []).rows

      refute inspect(dump) =~ token

      assert Repo.query!("SELECT token_hash FROM workshop_agents", []).rows == [
               [:crypto.hash(:sha256, token)]
             ]

      # It works, once, as that agent.
      assert json_response(get(agent(guest(), token), "/papi/workshop/agent/whoami"), 200)[
               "agent"
             ]["name"] == name
    end

    test "a member's: the approval stores none; the reveal mints it, then and only then" do
      owner = account("owner")
      member = account("member")
      ok!(member, :post, "/agents/requests")
      %{"id" => rid} = ok!(owner, :get, "/agents")["requests"] |> hd()
      ok!(owner, :post, "/agents/requests/#{rid}/approve")

      # Approved, nothing is minted yet.
      assert Repo.query!("SELECT count(*) FROM workshop_agents", []).rows == [[0]]
      assert ok!(member, :get, "/agents")["me"]["request"]["state"] == "approved"

      {answer, log} = with_log(fn -> ok!(member, :post, "/agents/reveal") end)
      token = answer["token"]
      refute log =~ token
      refute (member |> as(:get, "/agents")).resp_body =~ token
      refute (owner |> as(:get, "/agents")).resp_body =~ token
      refute (owner |> as(:get, "/bell")).resp_body =~ token

      assert json_response(get(agent(guest(), token), "/papi/workshop/agent/whoami"), 200)[
               "works_for"
             ] == member.name
    end
  end

  # What the PubSub delivered (the test conn's own answer, which the test
  # adapter also mails here, is not a broadcast).
  defp collect(acc) do
    receive do
      %Phoenix.Socket.Broadcast{} = msg -> collect([msg | acc])
      :workshop_inbox = msg -> collect([msg | acc])
      {:workshop_reader, _, _} = msg -> collect([msg | acc])
    after
      100 -> acc
    end
  end

  describe "a member's request" do
    test "an approver who is no longer an owner voids it; a member without a role cannot reveal" do
      owner = account("owner")
      member = account("member")
      ok!(member, :post, "/agents/requests")
      %{"id" => rid} = hd(ok!(owner, :get, "/agents")["requests"])
      ok!(owner, :post, "/agents/requests/#{rid}/approve")
      {:ok, _} = Workshop.Roles.grant(owner.name, "member", true)

      assert json_response(as(member, :post, "/agents/reveal"), 409)["error"]["code"] ==
               "approver_gone"

      assert Store.request(rid).state == "void"
      assert Repo.query!("SELECT count(*) FROM workshop_agents", []).rows == [[0]]

      # Asked again, approved by an owner; the member's role taken first.
      second = account("owner")
      ok!(member, :post, "/agents/requests")
      %{"id" => rid2} = hd(ok!(second, :get, "/agents")["requests"])
      ok!(second, :post, "/agents/requests/#{rid2}/approve")
      {:ok, _} = Workshop.Roles.revoke(member.name, true)
      assert unknown?(fn -> as(member, :post, "/agents/reveal") end)
      assert Repo.query!("SELECT count(*) FROM workshop_agents", []).rows == [[0]]
    end

    test "a declined request mints nothing, and may be asked again" do
      owner = account("owner")
      member = account("member")
      ok!(member, :post, "/agents/requests")
      %{"id" => rid} = hd(ok!(owner, :get, "/agents")["requests"])
      ok!(owner, :post, "/agents/requests/#{rid}/decline")
      assert json_response(as(member, :post, "/agents/reveal"), 409)
      assert ok!(member, :post, "/agents/requests")
    end
  end

  describe "the bell" do
    test "every add, request, approval, decline and removal rings the other owners and the person it is about" do
      owner = account("owner")
      other = account("owner")
      member = account("member")
      count = fn who -> ok!(who, :get, "/bell")["unread"] end
      lines = fn who -> Enum.map(ok!(who, :get, "/bell")["items"], & &1["line"]) end

      ok!(owner, :post, "/agents/mine")
      assert count.(other) == 1
      assert count.(owner) == 0
      assert count.(member) == 0
      assert "#{owner.name} added an agent" in lines.(other)

      ok!(member, :post, "/agents/requests")
      assert count.(owner) == 1
      assert "#{member.name} asked for an agent" in lines.(owner)

      %{"id" => rid} = hd(ok!(owner, :get, "/agents")["requests"])
      ok!(owner, :post, "/agents/requests/#{rid}/approve")
      assert "#{owner.name} approved #{member.name}'s request for an agent" in lines.(other)
      assert count.(member) == 1

      ok!(member, :post, "/agents/reveal")
      assert "#{member.name} added an agent" in lines.(other)

      agent_id = Store.unrevoked_agent(member.id).id
      ok!(other, :post, "/agents/#{agent_id}/revoke")
      assert "#{other.name} removed #{member.name}'s agent" in lines.(owner)
      assert "#{other.name} removed #{member.name}'s agent" in lines.(member)

      # Reading it in the bell's panel quiets it.
      items = ok!(owner, :get, "/bell")["items"]

      ok!(owner, :post, "/bell/read", %{
        "items" => Enum.map(items, &%{"subject" => &1["subject"], "at_ms" => &1["latest_ms"]})
      })

      assert count.(owner) == 0
      assert Enum.all?(items, &(&1["path"] == "/workshop/agent" or &1["subject"] =~ ~r/^\d+$/))
    end
  end

  describe "the bell's agent mark" do
    test "never past the newest event the reader sees: a huge id marks nothing ahead" do
      owner = account("owner")
      other = account("owner")
      count = fn who -> ok!(who, :get, "/bell")["unread"] end

      mark = fn ->
        ok!(other, :post, "/bell/read", %{
          "items" => [%{"subject" => "agent-999999999", "at_ms" => 0}]
        })
      end

      read = fn ->
        Repo.query!(
          "SELECT last_event_id FROM workshop_agent_event_reads WHERE user_id = $1::text::uuid",
          [other.id]
        ).rows
      end

      # Nothing for the reader yet: nothing written.
      mark.()
      assert read.() == []

      ok!(owner, :post, "/agents/mine")
      [[seen]] = Repo.query!("SELECT max(id) FROM workshop_agent_events", []).rows
      mark.()
      assert read.() == [[seen]]

      ok!(owner, :post, "/agents/mine/revoke")
      assert count.(other) == 1
    end
  end

  describe "a few a day" do
    test "an owner adds three agents a day; a member asks three times" do
      owner = account("owner")

      for _ <- 1..3 do
        ok!(owner, :post, "/agents/mine")
        ok!(owner, :post, "/agents/mine/revoke")
      end

      assert json_response(as(owner, :post, "/agents/mine"), 429)["error"]["code"] ==
               "agent_budget"

      assert Store.unrevoked_agent(owner.id) == nil

      member = account("member")

      for _ <- 1..3 do
        %{"request" => %{"id" => rid}} = ok!(member, :post, "/agents/requests")
        ok!(owner, :post, "/agents/requests/#{rid}/decline")
      end

      assert json_response(as(member, :post, "/agents/requests"), 429)["error"]["code"] ==
               "agent_budget"
    end
  end

  describe "online and the routing choice" do
    test "the decision, every combination" do
      for pref <- ~w(auto mine main), online <- [true, false] do
        assert Agents.route(pref, nil, online) == nil
      end

      assert Agents.route("auto", 7, true) == 7
      assert Agents.route("auto", 7, false) == nil
      assert Agents.route("mine", 7, true) == 7
      assert Agents.route("mine", 7, false) == 7
      assert Agents.route("main", 7, true) == nil
      assert Agents.route("main", 7, false) == nil
    end

    test "online is a check-in within the window; the window is the host's config" do
      assert Presence.online?(1_000, 1_000 + 59_999)
      refute Presence.online?(1_000, 1_000 + 60_000)
      refute Presence.online?(nil, 1_000)
      Application.put_env(:workshop, :online_window_s, 5)
      on_exit(fn -> Application.delete_env(:workshop, :online_window_s) end)
      refute Presence.online?(1_000, 6_000)
      assert Presence.online?(1_000, 5_999)
    end

    test "a poll is written at most every twenty seconds a node" do
      me = self()
      write = fn key -> send(me, {:wrote, key}) end
      d = Agents.deployer()
      Presence.seen(d, write, 100)
      Presence.seen(d, write, 119)
      Presence.seen(d, write, 120)
      assert_received {:wrote, "deployer"}
      assert_received {:wrote, "deployer"}
      refute_received {:wrote, _}
    end

    test "every choice, the builder online and offline, and going offline between two threads" do
      member = account("member")
      b = builder!(member)
      owner_of = fn -> get_in(new_thread(member), ["agent", "id"]) end

      # auto, never polled: offline, so the deployer.
      assert owner_of.() == nil
      assert ok!(member, :get, "/agents")["me"]["agent"]["online"] == false

      poll!(b.token)
      assert ok!(member, :get, "/agents")["me"]["agent"]["online"] == true
      assert owner_of.() == b.id

      Store.put_route_pref(member.id, "main")
      assert owner_of.() == nil
      Store.put_route_pref(member.id, "mine")
      assert owner_of.() == b.id

      # It stops checking in: a minute on, offline. auto: the deployer;
      # mine: still it.
      Repo.query!("UPDATE workshop_presence SET seen_at = seen_at - interval '61 seconds'", [])
      assert owner_of.() == b.id
      Store.put_route_pref(member.id, "auto")
      assert owner_of.() == nil

      # The thread's head says so.
      Store.put_route_pref(member.id, "mine")
      t = new_thread(member)
      assert t["agent"]["online"] == false
    end

    test "the deployer checks in too" do
      owner = account("owner")
      assert ok!(owner, :get, "/agents")["deployer"]["online"] == false
      agent() |> get("/papi/workshop/agent/inbox?after=0") |> json_response(200)
      assert ok!(owner, :get, "/agents")["deployer"]["online"] == true
    end
  end

  describe "moving a thread" do
    setup do
      owner = account("owner")
      member = account("member")
      other = account("member")
      b = builder!(member)
      Store.put_route_pref(member.id, "main")
      t = new_thread(member, "Start")
      %{owner: owner, member: member, other: other, b: b, tid: t["id"]}
    end

    defp lines(token, after_id),
      do:
        agent(guest(), token)
        |> get("/papi/workshop/agent/inbox?after=#{after_id}")
        |> json_response(200)

    test "the starter moves it to their agent and back; the line; the inbox; a line before stays",
         c do
      start = Store.latest_id()
      assert new_thread_owner(c) == nil
      # A line written before the move: the deployer's, and stays so.
      ok!(c.member, :post, "/threads/#{c.tid}/messages", %{"text" => "Before"})

      moved = ok!(c.member, :post, "/threads/#{c.tid}/agent", %{"to" => "mine"})
      assert moved["thread"]["agent"]["id"] == c.b.id
      assert moved["message"]["kind"] == "move"
      assert moved["message"]["body"] == "Moved to #{c.member.name}'s agent by #{c.member.name}"

      ok!(c.member, :post, "/threads/#{c.tid}/messages", %{"text" => "After"})

      builder = lines(c.b.token, start)["messages"]

      assert Enum.map(builder, &{&1["kind"], &1["text"]}) == [
               {"move", moved["message"]["body"]},
               {"text", "After"}
             ]

      assert hd(builder)["thread_id"] == c.tid
      assert hd(builder)["name"] == c.member.name

      deployer = lines(token(), start)["messages"] |> Enum.filter(&(&1["thread_id"] == c.tid))
      assert Enum.map(deployer, & &1["text"]) == ["Start", "Before"] -- ["Start"]

      # An owner moves it back: the deployer hears the move and what follows.
      back = ok!(c.owner, :post, "/threads/#{c.tid}/agent", %{"to" => "main"})
      assert back["thread"]["agent"] == nil
      assert back["message"]["body"] == "Moved to the main agent by #{c.owner.name}"
      ok!(c.member, :post, "/threads/#{c.tid}/messages", %{"text" => "Back"})

      deployer = lines(token(), start)["messages"] |> Enum.filter(&(&1["thread_id"] == c.tid))

      assert Enum.map(deployer, &{&1["kind"], &1["text"]}) |> Enum.take(-2) == [
               {"move", back["message"]["body"]},
               {"text", "Back"}
             ]

      refute Enum.any?(lines(c.b.token, start)["messages"], &(&1["text"] == "Back"))
    end

    test "who may: the starter and any owner; never another member, never to someone else's agent",
         c do
      assert json_response(as(c.other, :post, "/threads/#{c.tid}/agent", %{"to" => "mine"}), 404)

      # An owner's "mine" is the starter's agent, not the owner's.
      owners = builder!(c.owner)
      moved = ok!(c.owner, :post, "/threads/#{c.tid}/agent", %{"to" => "mine"})
      assert moved["thread"]["agent"]["id"] == c.b.id
      refute moved["thread"]["agent"]["id"] == owners.id
      assert json_response(as(c.owner, :post, "/threads/#{c.tid}/agent", %{"to" => "mine"}), 409)

      # The other member's thread: no agent of theirs to move to.
      theirs = new_thread(c.other)["id"]
      assert json_response(as(c.other, :post, "/threads/#{theirs}/agent", %{"to" => "mine"}), 422)
      assert json_response(as(c.other, :post, "/threads/#{theirs}/agent", %{"to" => "main"}), 409)

      assert json_response(
               as(c.member, :post, "/threads/#{c.tid}/agent", %{"to" => "theirs"}),
               422
             )

      # An agent's own thread has no starter to move to.
      made =
        agent()
        |> post("/papi/workshop/agent/messages", %{"title" => "News", "text" => "Hi"})
        |> json_response(200)

      assert json_response(
               as(c.owner, :post, "/threads/#{made["thread"]["id"]}/agent", %{"to" => "mine"}),
               422
             )
    end

    test "card answers still go only to the deployer", c do
      ok!(c.member, :post, "/threads/#{c.tid}/agent", %{"to" => "mine"})
      start = Store.latest_id()
      card = card(c.tid, "merge-" <> String.duplicate("d4", 20))
      ok!(c.owner, :post, "/messages/#{card.id}/answer", %{"answer" => "approve"})

      assert Enum.any?(lines(token(), start)["messages"], &(&1["kind"] == "answer"))
      refute Enum.any?(lines(c.b.token, start)["messages"], &(&1["kind"] == "answer"))
    end

    test "a builder revoked as it is moved to: nothing changes", c do
      Repo.query!("UPDATE workshop_agents SET revoked_at = now() WHERE id = $1", [c.b.id])
      assert {:error, :gone} = Store.move_thread(c.tid, c.b.id, c.member.id, "x")
      assert Store.thread(c.tid).agent == nil
    end
  end

  describe "the review's fixes" do
    test "a move has its own small budget and the post buckets; past them, 429 and nothing written" do
      member = account("member")
      builder!(member)
      Store.put_route_pref(member.id, "main")
      tid = new_thread(member)["id"]
      flip = fn to -> as(member, :post, "/threads/#{tid}/agent", %{"to" => to}) end

      for i <- 1..6 do
        assert flip.(if(rem(i, 2) == 1, do: "mine", else: "main")).status == 200
      end

      before =
        Repo.query!("SELECT count(*) FROM workshop_messages WHERE thread_id = $1", [tid]).rows

      refused = flip.("mine")
      assert json_response(refused, 429)["error"]["code"] == "rate_limited"

      assert Repo.query!("SELECT count(*) FROM workshop_messages WHERE thread_id = $1", [tid]).rows ==
               before

      assert Store.thread(tid).agent == nil

      # Each move spent from the person's posts too.
      assert Workshop.Limiter.used({"workshop:" <> member.id <> ":minute", 30, 60}) >= 7
    end

    test "a move past the day's budget writes nothing" do
      member = account("member")
      b = builder!(member)
      tid = Store.create_thread("T", member.id)

      assert {:error, {:budget, "full"}} =
               Store.move_thread(tid.id, b.id, member.id, "x", fn _ -> {:error, "full"} end)

      assert Store.thread(tid.id).agent == nil

      assert Repo.query!("SELECT count(*) FROM workshop_messages WHERE kind = 'move'", []).rows ==
               [[0]]
    end

    test "a move is no one's unread news and rings no bell" do
      owner = account("owner")
      member = account("member")
      builder!(member)
      Store.put_route_pref(member.id, "main")
      tid = new_thread(member)["id"]

      ok!(owner, :post, "/threads/#{tid}/read", %{
        "message_id" => Store.thread(tid).last_message_id
      })

      bell_before = ok!(owner, :get, "/bell")["unread"]

      ok!(member, :post, "/threads/#{tid}/agent", %{"to" => "mine"})

      row = Enum.find(ok!(owner, :get, "")["threads"], &(&1["id"] == tid))
      assert row["unread"] == 0
      assert ok!(owner, :get, "/bell")["unread"] == bell_before
    end

    test "a thread holding only asides is not moved, and stays no agent's" do
      owner = account("owner")
      member = account("member")
      builder!(member)
      Store.put_route_pref(member.id, "main")
      tid = ok!(member, :post, "/threads", %{"text" => "@#{owner.name} just us"})["thread"]["id"]
      refused = as(member, :post, "/threads/#{tid}/agent", %{"to" => "mine"})

      assert json_response(refused, 422)["error"]["message"] ==
               "Nothing here is for an agent yet."

      assert Store.agent_thread(tid) == nil
    end

    test "an approval expires after a day: as if never approved, and the member may ask again" do
      owner = account("owner")
      member = account("member")
      %{"request" => %{"id" => rid}} = ok!(member, :post, "/agents/requests")
      ok!(owner, :post, "/agents/requests/#{rid}/approve")

      Repo.query!(
        "UPDATE workshop_agent_requests SET decided_at = decided_at - interval '25 hours' WHERE id = $1",
        [rid]
      )

      assert json_response(as(member, :post, "/agents/reveal"), 409)["error"]["code"] ==
               "not_approved"

      assert ok!(member, :get, "/agents")["me"]["request"] == nil
      assert ok!(owner, :get, "/agents")["requests"] == []
      assert %{"request" => %{"state" => "pending"}} = ok!(member, :post, "/agents/requests")
      assert Store.request(rid).state == "void"
      assert Repo.query!("SELECT count(*) FROM workshop_agents", []).rows == [[0]]
    end

    test "an owner cancels an approval not yet revealed; it rings as a decline does" do
      owner = account("owner")
      other = account("owner")
      member = account("member")
      %{"request" => %{"id" => rid}} = ok!(member, :post, "/agents/requests")
      assert json_response(as(owner, :post, "/agents/requests/#{rid}/cancel"), 409)
      ok!(owner, :post, "/agents/requests/#{rid}/approve")

      # The owners see it waiting, approved.
      assert [%{"id" => ^rid, "state" => "approved"}] = ok!(other, :get, "/agents")["requests"]

      assert json_response(as(member, :post, "/agents/requests/#{rid}/cancel"), 404)

      assert %{"request" => %{"state" => "void"}} =
               ok!(other, :post, "/agents/requests/#{rid}/cancel")

      assert json_response(as(member, :post, "/agents/reveal"), 409)
      lines = Enum.map(ok!(owner, :get, "/bell")["items"], & &1["line"])
      assert "#{other.name} cancelled #{member.name}'s approval for an agent" in lines

      assert "#{other.name} cancelled #{member.name}'s approval for an agent" in Enum.map(
               ok!(member, :get, "/bell")["items"],
               & &1["line"]
             )
    end

    test "a cancel racing a reveal: exactly one lands" do
      owner = account("owner")
      member = account("member")
      %{"request" => %{"id" => rid}} = ok!(member, :post, "/agents/requests")
      ok!(owner, :post, "/agents/requests/#{rid}/approve")

      tasks = [
        Task.async(fn -> as(member, :post, "/agents/reveal").status end),
        Task.async(fn -> as(owner, :post, "/agents/requests/#{rid}/cancel").status end)
      ]

      statuses = Enum.map(tasks, &Task.await(&1, 10_000))
      assert Enum.sort(statuses) == [200, 409]
      agents = Repo.query!("SELECT count(*) FROM workshop_agents", []).rows
      assert agents == if(hd(statuses) == 200, do: [[1]], else: [[0]])
      assert Store.request(rid).state in ["revealed", "void"]
    end

    test "only a reader who may move a thread is told its starter's agent; no agent ever" do
      owner = account("owner")
      member = account("member")
      other = account("member")
      builder!(member)
      Store.put_route_pref(member.id, "main")
      made = ok!(member, :post, "/threads", %{"text" => "Bigger"})
      tid = made["thread"]["id"]
      assert made["thread"]["starter_agent"]["name"] == member.name <> "'s agent"

      assert ok!(member, :get, "/threads/#{tid}")["thread"]["starter_agent"]["name"] ==
               member.name <> "'s agent"

      assert Map.has_key?(ok!(owner, :get, "/threads/#{tid}")["thread"], "starter_agent")
      refute Map.has_key?(ok!(other, :get, "/threads/#{tid}")["thread"], "starter_agent")

      for row <- ok!(owner, :get, "")["threads"], do: refute(Map.has_key?(row, "starter_agent"))

      read = agent() |> get("/papi/workshop/agent/threads/#{tid}") |> json_response(200)
      refute Map.has_key?(read["thread"], "starter_agent")
      list = agent() |> get("/papi/workshop/agent/threads") |> json_response(200)
      for row <- list["threads"], do: refute(Map.has_key?(row, "starter_agent"))

      # Nor the channel's word of a move.
      Phoenix.PubSub.subscribe(Workshop.TestPubSub, "workshop:#{tid}")
      ok!(member, :post, "/threads/#{tid}/agent", %{"to" => "mine"})
      heard = collect([])
      assert heard != []
      refute inspect(heard) =~ "starter_agent"
    end

    test "an owner's role taken as the agent is written: no agent, no note" do
      owner = account("owner")
      Workshop.TestStore.stub(:role_locked, fn _ -> "member" end)
      assert json_response(as(owner, :post, "/agents/mine"), 404)
      assert Repo.query!("SELECT count(*) FROM workshop_agents", []).rows == [[0]]
      assert Repo.query!("SELECT count(*) FROM workshop_agent_events", []).rows == [[0]]
    end

    test "every agent made has its note, in the same transaction" do
      owner = account("owner")
      member = account("member")
      ok!(owner, :post, "/agents/mine")
      ok!(member, :post, "/agents/requests")
      %{"id" => rid} = hd(ok!(owner, :get, "/agents")["requests"])
      ok!(owner, :post, "/agents/requests/#{rid}/approve")
      ok!(member, :post, "/agents/reveal")

      assert Repo.query!(
               "SELECT count(*) FROM workshop_agents a WHERE NOT EXISTS " <>
                 "(SELECT 1 FROM workshop_agent_events e WHERE e.agent_id = a.id AND e.kind = 'added')",
               []
             ).rows == [[0]]
    end

    test "a builder revoked as a thread is started: the deployer's, the words kept" do
      member = account("member")
      b = builder!(member)
      Store.put_route_pref(member.id, "mine")

      Workshop.TestStore.stub(:create_thread, fn title, by, named, agent_id ->
        Store.revoke_agent(b.id)
        Store.create_thread(title, by, named, agent_id)
      end)

      made = ok!(member, :post, "/threads", %{"text" => "Do not lose me"})
      assert made["thread"]["agent"] == nil
      assert made["message"]["body"] == "Do not lose me"
    end
  end

  defp new_thread_owner(c), do: Store.thread(c.tid).agent
end
