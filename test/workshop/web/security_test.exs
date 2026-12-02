defmodule Workshop.Web.SecurityTest do
  @moduledoc """
  The Workshop's security model over HTTP and the socket (docs/workshop.md,
  "The security model"):

  - the owner's answer to a card needs the page's CSRF token: without it
    the write is refused and the card stays pending;
  - a read-only view of an account that holds a role (a session the host
    names no reader for) sees no Workshop anywhere: every door the unknown
    answer, `Workshop.me/1` nil, the socket's join `unmatched topic`;
  - with no token configured (or one under 32 bytes) the agent API is
    closed to every token, the dev one included.
  """
  use Workshop.ConnCase, async: false

  require Phoenix.ChannelTest

  defp refused?(fun), do: match?({:unknown, 404}, unknown_answer(fun))

  defp state(card_id) do
    [[state]] =
      Repo.query!("SELECT approval_state FROM workshop_messages WHERE id = $1", [card_id]).rows

    state
  end

  test "without the CSRF token the answer is refused and the card stays pending; with it, answered" do
    owner = account("owner")
    thread = Workshop.Store.create_thread("Ship", owner.id)
    c = card(thread.id, "deploy-csrf#{System.unique_integer([:positive])}")

    {conn, _token} = page(owner)
    refused = conn |> post("/papi/workshop/messages/#{c.id}/answer", %{"answer" => "approve"})
    assert json_response(refused, 403)["error"]["code"] == "csrf"
    assert state(c.id) == "pending"

    # A token that is not this session's is no better.
    {other, _} = page(owner)

    assert other
           |> put_req_header("x-csrf-token", "not-the-token")
           |> post("/papi/workshop/messages/#{c.id}/answer", %{"answer" => "approve"})
           |> json_response(403)

    assert state(c.id) == "pending"

    {conn, token} = page(owner)

    answered =
      conn
      |> put_req_header("x-csrf-token", token)
      |> post("/papi/workshop/messages/#{c.id}/answer", %{"answer" => "approve"})
      |> json_response(200)

    assert answered["card"]["card"]["state"] == "approved"
    assert state(c.id) == "approved"
  end

  test "a stranger is the unknown answer before forgery protection, never a 403" do
    {conn, _} = page(account(nil))

    assert refused?(fn ->
             conn |> post("/papi/workshop/messages/1/answer", %{"answer" => "approve"})
           end)

    assert refused?(fn ->
             guest()
             |> put_private(:plug_skip_csrf_protection, false)
             |> post("/papi/workshop/threads", %{"text" => "x"})
           end)
  end

  describe "a read-only view of a role-holder" do
    setup do
      target = account("owner")
      thread = Workshop.Store.create_thread("Private", target.id)
      c = card(thread.id, "deploy-view#{System.unique_integer([:positive])}")
      %{viewing: signed_in(target, viewing: true), thread: thread, card: c, target: target}
    end

    test "every Workshop door answers the unknown answer", ctx do
      %{viewing: viewing, thread: thread, card: c} = ctx

      doors = [
        {:get, "/papi/workshop"},
        {:get, "/papi/workshop?before=1_1"},
        {:get, "/papi/workshop?archived=all"},
        {:get, "/papi/workshop/threads/#{thread.id}"},
        {:post, "/papi/workshop/threads"},
        {:post, "/papi/workshop/threads/#{thread.id}/messages"},
        {:post, "/papi/workshop/threads/#{thread.id}/title"},
        {:post, "/papi/workshop/threads/#{thread.id}/archive"},
        {:post, "/papi/workshop/threads/#{thread.id}/unarchive"},
        {:post, "/papi/workshop/threads/#{thread.id}/read"},
        {:post, "/papi/workshop/threads/#{thread.id}/pin"},
        {:post, "/papi/workshop/threads/#{thread.id}/unpin"},
        {:post, "/papi/workshop/messages/#{c.id}/answer"},
        {:get, "/papi/workshop/files/1"},
        {:get, "/papi/workshop/releases"},
        {:get, "/papi/workshop/agents"},
        {:post, "/papi/workshop/agents/mine"},
        {:post, "/papi/workshop/agents/requests"},
        {:post, "/papi/workshop/agents/reveal"},
        {:post, "/papi/workshop/agents/route"},
        {:post, "/papi/workshop/threads/#{thread.id}/agent"}
      ]

      for {method, path} <- doors do
        conn = recycle(viewing)

        assert refused?(fn ->
                 case method do
                   :get ->
                     get(conn, path)

                   :post ->
                     post(conn, path, %{"text" => "x", "answer" => "approve", "title" => "x"})
                 end
               end),
               "#{method} #{path}"
      end

      assert refused?(fn -> get(recycle(viewing), "/workshop") end)
      assert refused?(fn -> get(recycle(viewing), "/workshop/t/#{thread.id}") end)
      assert state(c.id) == "pending"
    end

    test "the socket's join is an unmatched topic", ctx do
      session = %{"user_id" => ctx.target.id, "viewing" => true}

      {:ok, socket} =
        Phoenix.ChannelTest.connect(Workshop.TestSocket, %{}, connect_info: %{session: session})

      unmatched = {:error, %{reason: "unmatched topic"}}

      assert Phoenix.ChannelTest.subscribe_and_join(socket, Workshop.Channel, "workshop:lobby") ==
               unmatched

      assert Phoenix.ChannelTest.subscribe_and_join(
               socket,
               Workshop.Channel,
               "workshop:#{ctx.thread.id}"
             ) == unmatched
    end
  end

  @dev_token "dev-only-" <> "fake-workshop-token-not-a-secret"

  describe "the agent API in a prod-like configuration" do
    test "no token configured, or a short one: every token gets the unknown answer" do
      System.delete_env("WORKSHOP_AGENT_TOKEN")
      assert Application.get_env(:workshop, :dev_agent_token) == nil
      assert Workshop.Web.AgentDoor.configured() == nil

      for t <- [@dev_token, String.duplicate("a", 64), ""] do
        assert refused?(fn -> agent(guest(), t) |> get("/papi/workshop/agent/threads") end)
      end

      assert refused?(fn -> guest() |> get("/papi/workshop/agent/inbox?after=0") end)

      short = String.duplicate("s", 31)
      System.put_env("WORKSHOP_AGENT_TOKEN", short)
      assert refused?(fn -> agent(guest(), short) |> get("/papi/workshop/agent/threads") end)

      long = String.duplicate("L", 32)
      System.put_env("WORKSHOP_AGENT_TOKEN", long)
      assert agent(guest(), long) |> get("/papi/workshop/agent/threads") |> json_response(200)
      assert refused?(fn -> agent(guest(), @dev_token) |> get("/papi/workshop/agent/threads") end)
    end

    test "a dev server's fixed token opens it only while the environment names none" do
      System.delete_env("WORKSHOP_AGENT_TOKEN")
      Application.put_env(:workshop, :dev_agent_token, @dev_token)

      try do
        assert agent(guest(), @dev_token)
               |> get("/papi/workshop/agent/threads")
               |> json_response(200)

        System.put_env("WORKSHOP_AGENT_TOKEN", String.duplicate("e", 40))

        assert refused?(fn ->
                 agent(guest(), @dev_token) |> get("/papi/workshop/agent/threads")
               end)
      after
        Application.delete_env(:workshop, :dev_agent_token)
      end
    end

    test "the library's own config names no dev token" do
      for file <- Path.wildcard("config/*.exs") do
        refute File.read!(file) =~ "dev_agent_token", file
      end
    end
  end
end
