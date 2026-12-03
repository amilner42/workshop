defmodule Workshop.Handlers.MyAgent do
  @moduledoc """
  The people's doors for "My agent" (docs/workshop.md, "My agent"), under
  `path`, behind the same door as every people's route
  (`Workshop.Rules.enter/1`: 404 for anyone without a role) and the host's
  forgery protection on every POST:

      GET  agents                         the panel: the reader's agent, its routing choice,
                                          their request; an owner's requests and agents
      POST agents/mine                    an owner adds their own builder: the token, once
      POST agents/requests                a member asks for one
      POST agents/requests/:id/approve    an owner approves a member's request
      POST agents/requests/:id/decline    an owner declines it
      POST agents/requests/:id/cancel     an owner takes back an approval not yet revealed
      POST agents/reveal                  a member with an approved request: minted now, the token once
      POST agents/mine/revoke             the reader removes their own builder
      POST agents/:id/revoke              an owner removes anyone's
      POST agents/route {route}           the reader's choice for the threads they start
      POST threads/:id/agent {to}         move a thread between its starter's builder and the main agent

  A builder's token never opens these (they are people's doors: a
  session, never a bearer token). Nothing here makes a deployer or changes
  an agent's kind. A token is made only by `agents/mine` and
  `agents/reveal`, and is in that one answer alone (`private, no-store`):
  never stored, logged, broadcast, put in a URL, a bell note or any other
  answer. Minting and asking are a few a day an account, counted in
  Postgres. Every add, request, approval, decline and removal rings every
  owner's bell (and the person it is about), so an agent never appears
  quietly.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Agents, Presence, Rules, Wire}
  alias Workshop.Handlers.People

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  @doc "Moves one account may make a minute, and an hour (each is also a message: the post buckets too)."
  def moves_per_minute, do: 6
  def moves_per_hour, do: 30

  @doc "Builders one account may add (an owner's own, or a member's reveal) a day."
  def adds_per_day, do: 3
  @doc "Requests one member may file a day."
  def requests_per_day, do: 3

  def budget_message, do: "That's enough agents for one day. Try again tomorrow."

  defp acting(user_id) do
    case Workshop.Limiter.allow([
           {"workshop_act:" <> user_id <> ":minute", People.acts_per_minute(), 60}
         ]) do
      :ok -> :ok
      refused -> {:error, People.limited(refused)}
    end
  end

  defp within_day(user_id, kinds, most) do
    if @store.agent_events_today(user_id, kinds) < most,
      do: :ok,
      else: {:error, {:limited, "agent_budget", budget_message(), 3600}}
  end

  defp owner_only({_user_id, "owner"}), do: :ok
  defp owner_only(_), do: {:error, Rules.not_found()}

  defp member_only({_user_id, "member"}), do: :ok

  defp member_only(_),
    do: {:error, {:conflict, "owner_adds", "An owner adds their own agent: no request needed."}}

  defp parse_id(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, id} when id > 0 -> {:ok, id}
      _ -> {:error, Rules.not_found()}
    end
  end

  # Every owner's lobby (and so their bells) hears that agents changed;
  # nothing of a token rides on it.
  defp announce_agents do
    @store.announce({:lobby, object([{"thread_id", 0}, {"kind", "agents"}])})
  end

  # An act and its bell note, in one transaction: an agent (or an
  # answer) never exists without its note. The lobby is told after.
  defp with_event(kind, actor, subject_of, fun) do
    case @store.transaction(fn ->
           case fun.() do
             {:ok, value} ->
               {subject, agent_id} = subject_of.(value)
               {value, @store.add_agent_event(kind, actor, subject, agent_id)}

             {:error, error} ->
               @store.rollback(error)
           end
         end) do
      {:ok, {value, event_id}} ->
        announce_agents()
        Workshop.Bell.rang({:agent_event, event_id})
        {:ok, value}

      {:error, error} ->
        {:error, error}
    end
  end

  # ---------- The panel ----------

  defp agent_json(nil, _now_ms), do: nil

  defp agent_json(agent, now_ms) do
    object([
      {"id", agent.id},
      {"name", agent.name},
      {"online", Presence.online?(agent.seen_ms, now_ms)},
      {"last_seen_ms", agent.seen_ms},
      {"threads", agent.threads}
    ])
  end

  defp named(nil), do: nil
  defp named(id), do: object([{"id", id}, {"name", @store.name(id) || "Someone"}])

  defp request_json(nil), do: nil

  defp request_json(r) do
    object([
      {"id", r.id},
      {"state", r.state},
      {"user", named(r.user_id)},
      {"at_ms", r.at_ms},
      {"decided_by", named(r.decided_by)}
    ])
  end

  @doc """
  `GET agents`: `{me, deployer, requests, agents}`. `me` is the reader's
  `{role, agent, route, request}` (`agent` `{id, name, online,
  last_seen_ms, threads}` or null; `request` their open one or null);
  `deployer` `{name, online, last_seen_ms}`; for an owner, `requests` (the
  pending ones) and `agents` (every unrevoked builder and its person); for
  a member both are empty. No token is ever here.
  """
  def panel_json(reader, now_ms) do
    with {:ok, {user_id, role}} <- Rules.enter(reader) do
      owner? = role == "owner"
      seen = @store.seen_ms("deployer")

      {:ok,
       ok([
         {"me",
          object([
            {"id", user_id},
            {"role", role},
            {"agent", agent_json(@store.builder_of(user_id), now_ms)},
            {"route", @store.route_pref(user_id)},
            {"request", request_json(@store.open_request(user_id))}
          ])},
         {"deployer",
          object([
            {"name", @store.agent_label()},
            {"online", Presence.online?(seen, now_ms)},
            {"last_seen_ms", seen}
          ])},
         {"requests",
          if(owner?, do: Enum.map(@store.pending_requests(), &request_json/1), else: [])},
         {"agents",
          if(owner?,
            do:
              Enum.map(@store.unrevoked_agents(), fn a ->
                object([
                  {"id", a.id},
                  {"name", a.name},
                  {"person", named(a.user_id)},
                  {"active", a.active},
                  {"online", Presence.online?(a.seen_ms, now_ms)},
                  {"last_seen_ms", a.seen_ms},
                  {"threads", a.threads}
                ])
              end),
            else: []
          )}
       ])}
    end
  end

  # ---------- Adding ----------

  defp token_answer(%{agent: agent, token: token}) do
    {:ok,
     ok([
       {"agent", object([{"id", agent.id}, {"name", agent.name}])},
       # This answer alone carries it: shown once, never stored in clear.
       {"token", token}
     ])}
  end

  @doc """
  `POST agents/mine`: an owner adds their own builder. 404 for a member
  (they ask: `agents/requests`) and anyone without a role; 409 while they
  have one; three a day. `{agent, token}`: the only answer that ever holds
  the token.
  """
  def mine_json(reader) do
    with {:ok, {user_id, _} = who} <- Rules.enter(reader),
         :ok <- owner_only(who),
         :ok <- acting(user_id),
         :ok <- no_agent(user_id),
         :ok <- within_day(user_id, ["added"], adds_per_day()),
         {:ok, minted} <-
           with_event("added", user_id, &{user_id, &1.agent.id}, fn ->
             # Still an owner as it is written (the role row held).
             if @store.role_locked(user_id) == "owner",
               do: added(Agents.mint_for(user_id)),
               else: {:error, Rules.not_found()}
           end) do
      token_answer(minted)
    end
  end

  defp no_agent(user_id) do
    if @store.unrevoked_agent(user_id),
      do: {:error, {:conflict, "has_agent", "You have an agent: remove it first."}},
      else: :ok
  end

  defp added({:ok, minted}), do: {:ok, minted}

  defp added({:error, :has_agent}),
    do: {:error, {:conflict, "has_agent", "You have an agent: remove it first."}}

  @doc """
  `POST agents/requests`: a member asks for a builder; any owner may
  approve it. 409 for an owner (they add their own), while one is open, or
  while they have an agent; three a day. `{request}`.
  """
  def ask_json(reader) do
    with {:ok, {user_id, _} = who} <- Rules.enter(reader),
         :ok <- member_only(who),
         :ok <- acting(user_id),
         :ok <- no_agent(user_id),
         :ok <- within_day(user_id, ["requested"], requests_per_day()),
         {:ok, request} <-
           with_event("requested", user_id, fn _ -> {user_id, nil} end, fn ->
             filed(@store.insert_request(user_id))
           end) do
      {:ok, ok([{"request", request_json(request)}])}
    end
  end

  defp filed({:ok, r}), do: {:ok, r}

  defp filed({:error, :open}),
    do: {:error, {:conflict, "request_open", "You have asked already: an owner will answer."}}

  @doc """
  `POST agents/requests/:id/approve` and `/decline`: an owner answers a
  pending request, once (409 after). 404 for anyone else. Approving stores
  only the approval: no token exists until the member reveals it.
  `{request}`.
  """
  def decide_json(reader, raw_id, state) when state in ["approved", "declined"] do
    with {:ok, {user_id, _} = who} <- Rules.enter(reader),
         :ok <- owner_only(who),
         :ok <- acting(user_id),
         {:ok, id} <- parse_id(raw_id),
         %{} = request <- @store.request(id) || {:error, Rules.not_found()},
         {:ok, _} <-
           with_event(state, user_id, fn _ -> {request.user_id, nil} end, fn ->
             with :ok <- decided(@store.decide_request(id, state, user_id)), do: {:ok, id}
           end) do
      {:ok, ok([{"request", request_json(@store.request(id))}])}
    end
  end

  @doc """
  `POST agents/requests/:id/cancel`: an owner takes back an approval its
  member has not revealed (it rings the bell as a decline does). 409 when
  it is not an approval waiting (revealed already, expired, or answered
  otherwise); 404 for anyone but an owner. `{request}`.
  """
  def cancel_json(reader, raw_id) do
    with {:ok, {user_id, _} = who} <- Rules.enter(reader),
         :ok <- owner_only(who),
         :ok <- acting(user_id),
         {:ok, id} <- parse_id(raw_id),
         %{} = request <- @store.request(id) || {:error, Rules.not_found()},
         {:ok, _} <-
           with_event("cancelled", user_id, fn _ -> {request.user_id, nil} end, fn ->
             if @store.cancel_request(id, user_id),
               do: {:ok, id},
               else: {:error, {:conflict, "not_waiting", "No approval is waiting there."}}
           end) do
      {:ok, ok([{"request", request_json(@store.request(id))}])}
    end
  end

  defp decided(true), do: :ok

  defp decided(false),
    do: {:error, {:conflict, "answered", "That request was answered already."}}

  @doc """
  `POST agents/reveal`: a member whose request an owner approved gets
  their builder now, minted at this moment (`Workshop.Agents.reveal_for/1`
  re-checks the approval, that its approver is an owner now and that the
  member holds a role). 404 for anyone without a role; 409 with nothing
  approved, or an approver no longer an owner (the approval is void: ask
  again). `{agent, token}`, the only answer that ever holds it.
  """
  def reveal_json(reader) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         :ok <- within_day(user_id, ["added"], adds_per_day()),
         {:ok, minted} <- revealed(Agents.reveal_for(user_id)) do
      # Its bell note was written in the reveal's own transaction.
      announce_agents()
      Workshop.Bell.rang({:agent_event, Map.get(minted.agent, :event_id)})
      token_answer(minted)
    end
  end

  defp revealed({:ok, minted}), do: {:ok, minted}

  defp revealed({:error, :not_approved}),
    do: {:error, {:conflict, "not_approved", "No approved request to reveal."}}

  defp revealed({:error, :approver_gone}),
    do:
      {:error,
       {:conflict, "approver_gone", "The owner who approved it is no longer one: ask again."}}

  defp revealed({:error, :has_agent}),
    do: {:error, {:conflict, "has_agent", "You have an agent: remove it first."}}

  defp revealed({:error, :no_role}), do: {:error, Rules.not_found()}

  # ---------- Removing ----------

  @doc "`POST agents/mine/revoke`: the reader's own builder, revoked. 409 without one. `{}`."
  def revoke_mine_json(reader) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         %{} = agent <-
           @store.unrevoked_agent(user_id) ||
             {:error, {:conflict, "no_agent", "You have no agent."}} do
      revoke(user_id, agent.id, user_id)
    end
  end

  @doc "`POST agents/:id/revoke`: an owner revokes anyone's builder. 404 for anyone else, or none. `{}`."
  def revoke_json(reader, raw_id) do
    with {:ok, {user_id, _} = who} <- Rules.enter(reader),
         :ok <- owner_only(who),
         :ok <- acting(user_id),
         {:ok, id} <- parse_id(raw_id),
         %{} = agent <- @store.unrevoked_agent_by_id(id) || {:error, Rules.not_found()} do
      revoke(user_id, agent.id, agent.user_id)
    end
  end

  defp revoke(actor, agent_id, subject) do
    with_event("removed", actor, fn _ -> {subject, agent_id} end, fn ->
      if @store.revoke_agent(agent_id), do: {:ok, agent_id}, else: {:error, :already}
    end)

    {:ok, ok([])}
  end

  # ---------- Routing ----------

  @doc "`POST agents/route {route}`: `auto`, `mine` or `main` for the threads the reader starts. `{route}`."
  def route_json(reader, body) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         {:ok, route} <- People.field(body, "route", &(&1 in Agents.routes())) do
      @store.put_route_pref(user_id, route)
      {:ok, ok([{"route", route}])}
    end
  end

  @doc """
  `POST threads/:id/agent {to: "mine" | "main"}`: move this thread
  between its starter's own builder and the main agent (the deployer),
  from now on: a line written before the move stays with whoever had the
  thread. The thread's starter or any owner; anyone else is told it is
  not there (404). Never to anyone else's builder. A visible line ("Moved
  to the main agent by Ann") and one in the new agent's inbox; a move is
  information, never an approval. `{message, thread}`.
  """
  def move_json(reader, raw_id, body, now_ms) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         {:ok, id} <- parse_id(raw_id),
         %{} = thread <- @store.thread(id) || {:error, Rules.not_found()},
         :ok <- may_move(user_id, role, thread),
         {:ok, to} <- People.field(body, "to", &(&1 in ["mine", "main"])),
         :ok <- for_an_agent(thread.id),
         {:ok, {target_id, target_name}} <- target(to, thread),
         # A move is a message row: its own small budget, the post
         # buckets, then the day's budget inside the write.
         :ok <- move_budget(user_id),
         mover = @store.name(user_id) || "Someone",
         {:ok, message} <-
           moved(
             @store.move_thread(
               thread.id,
               target_id,
               user_id,
               "Moved to #{target_name} by #{mover}",
               &Rules.budget(&1, 0)
             )
           ) do
      thread = @store.thread(thread.id) || thread
      People.announce_message(thread, message, nil)
      @store.announce({:thread, thread.id, "thread", Wire.thread_json(thread, 0, now_ms)})
      @store.announce(:inbox)

      {:ok,
       ok([
         {"message", Wire.message_json(message, nil)},
         {"thread", Wire.thread_json(thread, 0, now_ms, starter: true)}
       ])}
    end
  end

  defp move_budget(user_id) do
    case Workshop.Limiter.allow(
           [
             {"workshop_move:" <> user_id <> ":minute", moves_per_minute(), 60},
             {"workshop_move:" <> user_id <> ":hour", moves_per_hour(), 3600}
           ] ++ People.buckets(user_id)
         ) do
      :ok -> :ok
      refused -> {:error, People.limited(refused)}
    end
  end

  # A thread that holds only asides is not there for any agent: a move
  # must not make it so.
  defp for_an_agent(thread_id) do
    if @store.agent_thread(thread_id),
      do: :ok,
      else: {:error, invalid("Nothing here is for an agent yet.")}
  end

  defp may_move(user_id, role, thread) do
    if role == "owner" or (thread.created_by != nil and thread.created_by == user_id),
      do: :ok,
      else: {:error, Rules.not_found()}
  end

  defp target("main", %{agent: nil}),
    do: {:error, {:conflict, "already", "The main agent has this thread already."}}

  defp target("main", _thread), do: {:ok, {nil, "the main agent"}}

  defp target("mine", %{starter_agent: nil}),
    do:
      {:error,
       invalid("Only a thread whose starter has an agent of their own moves to that agent.")}

  defp target("mine", %{starter_agent: %{id: id}, agent: %{id: id}}),
    do: {:error, {:conflict, "already", "Their agent has this thread already."}}

  defp target("mine", %{starter_agent: %{id: id, name: name}}), do: {:ok, {id, name}}

  defp moved({:ok, message}), do: {:ok, message}
  defp moved({:error, {:budget, sentence}}), do: {:error, People.over_budget(sentence)}
  defp moved({:error, :gone}), do: {:error, invalid("That agent is no longer there.")}
  # A thread that stays with the main agent for good: never moved.
  defp moved({:error, :fixed}), do: {:error, invalid("That thread stays with the main agent.")}
end
