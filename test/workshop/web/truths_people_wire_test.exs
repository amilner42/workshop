defmodule Workshop.Web.TruthsPeopleWireTest do
  @moduledoc """
  What the people's client needs of the knowledge base (docs/workshop.md,
  "The wire: people"; docs/client.md, "Knowledge"):

  - the list's answer says whether truths are on (`truths`), so a page
    draws its Knowledge tab only then;
  - `GET truths?state=unreviewed` (builders' live truths no owner has
    confirmed) and `state=flagged` (disputed, or live with an open flag);
  - a cited truth carries `confirmed` and `reviewed`, as every truth does;
  - a truth's bell entry names its `event`.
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

  defp ids(conn), do: conn |> ok!() |> Map.fetch!("truths") |> Enum.map(& &1["id"]) |> Enum.sort()

  describe "the switch, on the list" do
    setup do
      on_exit(fn -> Application.put_env(:workshop, :truths, true) end)
      :ok
    end

    test "every list's answer says on or off" do
      owner = account("owner")

      for path <- ["", "?archived=1", "?archived=all"] do
        assert person_get(owner, path) |> ok!() |> Map.fetch!("truths") == "on", path
      end

      Application.put_env(:workshop, :truths, false)

      for path <- ["", "?archived=1", "?archived=all"] do
        assert person_get(owner, path) |> ok!() |> Map.fetch!("truths") == "off", path
      end
    end
  end

  describe "the list's states" do
    test "unreviewed: a builder's live truths no owner confirmed; a member's confirmation is no review" do
      owner = account("owner")
      member = account("member")
      other = account("member")
      b = mint(member, "Kit")
      mine = thread(b.token, "Mine")
      theirs = save(mine, %{"line" => "A builder's."}, b.token)["id"]
      reviewed = save(mine, %{"line" => "Reviewed by an owner."}, b.token)["id"]
      deployer = save(thread(), %{"line" => "The deployer's."})["id"]

      person_post(owner, "/truths/#{reviewed}/confirm") |> ok!()
      person_post(other, "/truths/#{theirs}/confirm") |> ok!()

      assert ids(person_get(owner, "/truths?state=unreviewed")) == [theirs]
      refute deployer in ids(person_get(owner, "/truths?state=unreviewed"))

      person_post(owner, "/truths/#{theirs}/dispute") |> ok!()
      assert ids(person_get(owner, "/truths?state=unreviewed")) == []
    end

    test "flagged: disputed ones and live ones with an open flag; a dismissed flag leaves" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Flo")
      t = thread()
      flagged = save(t, %{"line" => "Flagged soon."})["id"]
      disputed = save(t, %{"line" => "Disputed soon."})["id"]
      plain = save(t, %{"line" => "Plain."})["id"]

      agent_post("/truths/#{flagged}/dispute", %{"reason" => "Looks old."}, b.token) |> ok!()
      person_post(owner, "/truths/#{disputed}/dispute") |> ok!()

      assert ids(person_get(owner, "/truths?state=flagged")) == Enum.sort([flagged, disputed])
      refute plain in ids(person_get(owner, "/truths?state=flagged"))

      tags = person_get(owner, "/truths?state=flagged") |> ok!() |> Map.fetch!("tags")
      assert [%{"tag" => "deploy", "count" => 2}] = tags

      person_post(owner, "/truths/#{flagged}/dismiss") |> ok!()
      assert ids(person_get(owner, "/truths?state=flagged")) == [disputed]
    end

    test "any other state is refused as before" do
      assert {422, _} = person_get(account("owner"), "/truths?state=nope") |> refused()
    end
  end

  describe "a cited truth" do
    test "carries confirmed and reviewed, as every truth does" do
      owner = account("owner")
      member = account("member")
      t = thread()
      a = save(t, %{"line" => "A."})["id"]
      c = save(t, %{"line" => "C."})["id"]
      person_post(owner, "/truths/#{a}/confirm") |> ok!()
      person_post(member, "/truths/#{c}/confirm") |> ok!()

      sent =
        agent_post("/messages", %{"thread_id" => t, "text" => "Done.", "cites" => [a, c]})
        |> ok!()

      shown =
        person_get(owner, "/threads/#{t}")
        |> ok!()
        |> Map.fetch!("messages")
        |> Enum.find(&(&1["id"] == sent["message"]["id"]))

      by = Map.new(shown["cites"], &{&1["id"], &1})
      assert %{"reviewed" => true, "confirmed" => %{"by_role" => "owner", "days" => 0}} = by[a]
      assert %{"reviewed" => false, "confirmed" => %{"by_role" => "member"}} = by[c]
    end
  end

  describe "the bell" do
    test "a truth's entry names its event; other entries name none" do
      owner = account("owner")
      member = account("member")
      t = thread()
      id = save(t)["id"]
      person_post(member, "/truths/#{id}/dispute", %{"reason" => "It changed."}) |> ok!()

      items = person_get(owner, "/bell") |> ok!() |> Map.fetch!("items")
      truth = Enum.find(items, &(&1["kind"] == "truth"))
      assert truth["event"] == "disputed"
      assert truth["excerpt"] == "Truth ##{id}"

      for item <- items, item["kind"] != "truth" do
        assert Map.has_key?(item, "event") and item["event"] == nil
      end
    end
  end

  describe "the switch off, for the new states" do
    setup do
      on_exit(fn -> Application.put_env(:workshop, :truths, true) end)
      :ok
    end

    test "unreviewed and flagged answer empty, with no tags" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Off")
      mine = thread(b.token, "Mine")
      save(mine, %{"line" => "A builder's."}, b.token)
      d = save(thread(), %{"line" => "Disputed."})["id"]
      person_post(owner, "/truths/#{d}/dispute") |> ok!()

      Application.put_env(:workshop, :truths, false)

      for state <- ["unreviewed", "flagged"] do
        answer = person_get(owner, "/truths?state=#{state}") |> ok!()
        assert answer["truths"] == [] and answer["tags"] == [], state
      end
    end
  end

  describe "a correction thread is named by the server" do
    test "truth_id on the people's list and thread read; null for any other thread" do
      owner = account("owner")
      t = thread()
      id = save(t)["id"]
      fixed = person_post(owner, "/truths/#{id}/dispute") |> ok!()
      c = fixed["thread"]["id"]
      assert fixed["thread"]["truth_id"] == id

      listed = person_get(owner, "") |> ok!() |> Map.fetch!("threads") |> Map.new(&{&1["id"], &1})
      assert listed[c]["truth_id"] == id
      assert Map.has_key?(listed[t], "truth_id") and listed[t]["truth_id"] == nil

      for path <- ["?archived=1", "?archived=all"] do
        for row <- person_get(owner, path) |> ok!() |> Map.fetch!("threads") do
          assert Map.has_key?(row, "truth_id"), path
        end
      end

      assert person_get(owner, "/threads/#{c}") |> ok!() |> get_in(["thread", "truth_id"]) == id
      assert person_get(owner, "/threads/#{t}") |> ok!() |> get_in(["thread", "truth_id"]) == nil
    end

    test "the agent's wire is unchanged: no truth_id on its list or thread read" do
      t = thread()
      id = save(t)["id"]
      person_post(account("owner"), "/truths/#{id}/dispute") |> ok!()

      for row <- agent_get("/threads") |> ok!() |> Map.fetch!("threads") do
        refute Map.has_key?(row, "truth_id")
      end

      refute agent_get("/threads/#{t}")
             |> ok!()
             |> Map.fetch!("thread")
             |> Map.has_key?("truth_id")
    end

    test "a disputed truth names its correction thread (people only); kept, none" do
      owner = account("owner")
      id = save(thread())["id"]
      c = person_post(owner, "/truths/#{id}/dispute") |> ok!() |> get_in(["thread", "id"])

      assert person_get(owner, "/truths/#{id}")
             |> ok!()
             |> get_in(["truth", "correction_thread_id"]) == c

      assert person_get(owner, "/truths?state=flagged")
             |> ok!()
             |> Map.fetch!("truths")
             |> hd()
             |> Map.fetch!("correction_thread_id") == c

      person_post(owner, "/truths/#{id}/keep") |> ok!()

      assert person_get(owner, "/truths/#{id}")
             |> ok!()
             |> get_in(["truth", "correction_thread_id"]) == nil
    end

    test "wrong-<number> is kept for correction threads: no agent or person names a thread so" do
      owner = account("owner")
      t = thread()

      for title <- ["wrong-17", "  WRONG-17 ", "Wrong-9"] do
        assert {422, "validation_failed"} =
                 agent_post("/threads/#{t}/title", %{"title" => title}) |> refused(),
               title

        assert {422, "validation_failed"} =
                 person_post(owner, "/threads/#{t}/title", %{"title" => title}) |> refused(),
               title
      end

      made =
        agent_post("/messages", %{"title" => "wrong-17", "text" => "Starting."}) |> ok!()

      refute made["thread"]["title"] =~ ~r/^wrong-\d+$/i

      by_words = agent_post("/messages", %{"text" => "wrong-18"}) |> ok!()
      refute by_words["thread"]["title"] =~ ~r/^wrong-\d+$/i

      person = person_post(owner, "/threads", %{"text" => "wrong-19"}) |> ok!()
      refute person["thread"]["title"] =~ ~r/^wrong-\d+$/i

      assert agent_post("/threads/#{t}/title", %{"title" => "wrong-ish words"}) |> ok!()
    end
  end

  describe "what this reader may do (`may`), from the rules the doors enforce" do
    defp may(user, id), do: person_get(user, "/truths/#{id}") |> ok!() |> get_in(["truth", "may"])

    test "on a live truth: an owner confirms (again), pins, retires; a member confirms, never their own builder's" do
      owner = account("owner")
      member = account("member")
      b = mint(member, "Mia")
      mine = thread(b.token, "Mine")
      own = save(mine, %{"line" => "Mine."}, b.token)["id"]
      other = save(thread(), %{"line" => "The deployer's."})["id"]
      person_post(owner, "/truths/#{other}/confirm") |> ok!()

      assert %{
               "confirm" => true,
               "dispute" => true,
               "dismiss" => false,
               "keep" => false,
               "withdraw" => false,
               "pin" => true,
               "unpin" => false,
               "retire" => true
             } = may(owner, other)

      assert %{"confirm" => false, "dispute" => true, "pin" => false, "retire" => false} =
               may(member, own)

      assert {403, "own_agent"} = person_post(member, "/truths/#{own}/confirm") |> refused()
      assert %{"confirm" => true} = may(member, other)
      assert person_post(member, "/truths/#{other}/confirm") |> ok!()

      person_post(owner, "/truths/#{other}/pin") |> ok!()
      assert %{"pin" => false, "unpin" => true} = may(owner, other)
    end

    test "flags: anyone dismisses; disputed: the disputer withdraws, an owner keeps, another member neither" do
      owner = account("owner")
      member = account("member")
      other = account("member")
      b = mint(account("member"), "Fl")
      id = save(thread())["id"]
      agent_post("/truths/#{id}/dispute", %{"reason" => "Old?"}, b.token) |> ok!()
      assert %{"dismiss" => true} = may(member, id)

      c = person_post(member, "/truths/#{id}/dispute") |> ok!() |> get_in(["thread", "id"])

      assert %{"keep" => false, "withdraw" => true, "confirm" => false, "dispute" => false} =
               may(member, id)

      assert %{"keep" => true, "withdraw" => false, "retire" => true} = may(owner, id)
      assert %{"keep" => false, "withdraw" => false} = may(other, id)
      assert {404, _} = person_post(other, "/truths/#{id}/keep") |> refused()

      header =
        person_get(member, "/threads/#{c}") |> ok!() |> get_in(["correction", "truth", "may"])

      assert %{"withdraw" => true, "keep" => false} = header
    end

    test "every answer that carries one truth for this reader says it: list, pinned, acts" do
      owner = account("owner")
      id = save(thread())["id"]

      assert person_get(owner, "/truths")
             |> ok!()
             |> Map.fetch!("truths")
             |> hd()
             |> Map.has_key?("may")

      answer = person_post(owner, "/truths/#{id}/pin") |> ok!()
      assert %{"unpin" => true} = answer["truth"]["may"]

      assert person_get(owner, "/truths/pinned")
             |> ok!()
             |> Map.fetch!("truths")
             |> hd()
             |> Map.has_key?("may")

      assert %{"truth" => %{"may" => %{"confirm" => true}}} =
               person_post(owner, "/truths/#{id}/confirm") |> ok!()
    end
  end

  describe "one truth alone" do
    test "?part=truth answers the truth and what the reader may do, not its story" do
      owner = account("owner")
      id = save(thread())["id"]
      conn = person_get(owner, "/truths/#{id}?part=truth")

      assert Jason.decode!(conn.resp_body, objects: :ordered_objects).values
             |> Enum.map(&elem(&1, 0)) ==
               ["ok", "truth"]

      truth = ok!(conn)["truth"]
      assert truth["id"] == id
      assert truth["may"]["confirm"] == true
      assert person_get(owner, "/truths/#{id}") |> ok!() |> Map.has_key?("history")
      assert {422, "validation_failed"} = person_get(owner, "/truths/#{id}?part=all") |> refused()
      assert {404, _} = person_get(account(nil), "/truths/#{id}?part=truth") |> refused()
    end
  end
end
