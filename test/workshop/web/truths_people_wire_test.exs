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
end
