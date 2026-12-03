defmodule Workshop.Truths.Store do
  @moduledoc """
  The knowledge base's IO (docs/workshop.md, "Truths"): the rows of
  `workshop_truths` and its tables, and every transition, each one
  transaction that locks the truth's row and checks the state it comes
  from. Called only by `Workshop.Handlers.Truths`, `Workshop.Truths.Wire`
  and the bell (`truths_are_data_test.exs`).

  **Every query an agent's read runs names `live_sql/1`**: the one SQL
  fragment that says which truths an agent may read (the live ones); a
  truth already in hand is asked of `Workshop.Truths.agent_may_read?/2`.
  """

  alias Workshop.{Config, Truths}

  defp repo, do: Config.repo()
  defp query!(sql, params), do: repo().query!(sql, params)

  @doc """
  The one SQL fragment for what an agent may read: a live truth
  (`state = 'active'`), of the truths' table under the alias `t`.
  """
  def live_sql(t \\ "t"), do: "#{t}.state = 'active'"

  @now "(now() AT TIME ZONE 'UTC')"
  defp ms(col), do: "(extract(epoch from #{col}) * 1000)::bigint"

  @agent_name "(coalesce((SELECT u.name FROM users u WHERE u.id = a.user_id), 'Someone') || '''s agent')"

  @cols """
  t.id, t.line, t.use_when, t.body, t.state, t.replaces_id,
  (SELECT n.id FROM workshop_truths n WHERE n.replaces_id = t.id),
  t.retired_reason, t.thread_id, t.message_id, t.author_kind, t.agent_id,
  (SELECT #{@agent_name} FROM workshop_agents a WHERE a.id = t.agent_id),
  t.asked_by::text, (SELECT u.name FROM users u WHERE u.id = t.asked_by),
  (extract(epoch from t.inserted_at) * 1000)::bigint,
  (extract(epoch from t.confirmed_at) * 1000)::bigint,
  t.confirmed_by::text, (SELECT u.name FROM users u WHERE u.id = t.confirmed_by),
  t.pinned_at IS NOT NULL,
  (extract(epoch from t.valid_until) * 1000)::bigint,
  t.boots, t.finds, t.gets, t.cites,
  coalesce((SELECT array_agg(g.tag ORDER BY g.tag) FROM workshop_truth_tags g WHERE g.truth_id = t.id), '{}'),
  (SELECT d.thread_id FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open')
  """

  defp truth_map([
         id,
         line,
         use_when,
         body,
         state,
         replaces,
         replaced_by,
         retired_reason,
         thread_id,
         message_id,
         author_kind,
         agent_id,
         agent_name,
         asked_by,
         asked_name,
         created_ms,
         confirmed_ms,
         confirmed_by,
         confirmed_name,
         pinned,
         ended_ms,
         boots,
         finds,
         gets,
         cites,
         tags,
         correction_thread_id
       ]) do
    %{
      id: id,
      line: line,
      use_when: use_when,
      body: body,
      state: state,
      replaces: replaces,
      replaced_by: replaced_by,
      retired_reason: retired_reason,
      thread_id: thread_id,
      message_id: message_id,
      author_kind: author_kind,
      agent_id: agent_id,
      agent_name: agent_name,
      asked_by: asked_by && %{id: asked_by, name: asked_name || "Someone"},
      created_ms: created_ms,
      confirmed_ms: confirmed_ms,
      confirmed_by: confirmed_by && %{id: confirmed_by, name: confirmed_name || "Someone"},
      pinned: pinned,
      ended_ms: ended_ms,
      reads: %{boots: boots, finds: finds, gets: gets, cites: cites},
      tags: tags || [],
      correction_thread_id: correction_thread_id
    }
  end

  defp truths(sql, params), do: query!(sql, params).rows |> Enum.map(&truth_map/1)

  @doc "A truth in any state (people's reads; a handler's check), or nil."
  def get(id) when is_integer(id) do
    case truths("SELECT #{@cols} FROM workshop_truths t WHERE t.id = $1", [id]) do
      [t] -> t
      _ -> nil
    end
  end

  @doc "Truths by id, in any state: `%{id => truth}`."
  def get_many([]), do: %{}

  def get_many(ids) do
    "SELECT #{@cols} FROM workshop_truths t WHERE t.id = ANY($1)"
    |> truths([Enum.uniq(ids)])
    |> Map.new(&{&1.id, &1})
  end

  @doc "A live truth (an agent's read), or nil."
  def get_live(id) when is_integer(id) do
    case truths("SELECT #{@cols} FROM workshop_truths t WHERE t.id = $1 AND #{live_sql()}", [id]) do
      [t] -> t
      _ -> nil
    end
  end

  @doc """
  Of `ids`, those an agent may not lean on (not live, or not there), as
  `%{id, state, replaced_by}` (`state` nil for none there); [] when every
  one is live.
  """
  def not_live(ids) do
    ids = Enum.uniq(ids)

    found =
      query!(
        "SELECT t.id, t.state, (SELECT n.id FROM workshop_truths n WHERE n.replaces_id = t.id) " <>
          "FROM workshop_truths t WHERE t.id = ANY($1)",
        [ids]
      ).rows
      |> Map.new(fn [id, state, by] -> {id, %{id: id, state: state, replaced_by: by}} end)

    for id <- ids, row = Map.get(found, id), row == nil or row.state != "active" do
      row || %{id: id, state: nil, replaced_by: nil}
    end
  end

  @doc "Bump a read counter (`boots`, `finds`, `gets`, `cites`) by one on each truth, one statement."
  def bump(_column, []), do: :ok

  def bump(column, ids) when column in [:boots, :finds, :gets, :cites] do
    used = if column == :boots, do: "", else: ", last_used_at = #{@now}"

    query!(
      "UPDATE workshop_truths SET #{column} = #{column} + 1#{used} WHERE id = ANY($1)",
      [Enum.uniq(ids)]
    )

    :ok
  end

  # ---------- An agent's reads ----------

  @doc """
  `brief`'s rows: the live pinned truths, the ids of pinned truths now
  disputed, every live unpinned truth's one-liner under each of its tags,
  and the counts.
  """
  def brief do
    pinned =
      truths(
        "SELECT #{@cols} FROM workshop_truths t WHERE t.pinned_at IS NOT NULL AND #{live_sql()} " <>
          "ORDER BY t.pinned_at, t.id",
        []
      )

    withheld_pinned =
      query!(
        "SELECT t.id FROM workshop_truths t WHERE t.pinned_at IS NOT NULL AND t.state = 'disputed' ORDER BY t.id",
        []
      ).rows
      |> List.flatten()

    index =
      query!(
        "SELECT g.tag, t.id, t.line, t.use_when, #{ms("t.inserted_at")}, #{ms("t.confirmed_at")} " <>
          "FROM workshop_truth_tags g JOIN workshop_truths t ON t.id = g.truth_id " <>
          "WHERE #{live_sql()} AND t.pinned_at IS NULL ORDER BY g.tag, t.id",
        []
      ).rows
      |> Enum.chunk_by(&hd/1)
      |> Enum.map(fn rows ->
        {hd(hd(rows)),
         Enum.map(rows, fn [_, id, line, use_when, created, confirmed] ->
           %{id: id, line: line, use_when: use_when, created_ms: created, confirmed_ms: confirmed}
         end)}
      end)

    [[live, disputed]] =
      query!(
        "SELECT count(*) FILTER (WHERE #{live_sql()}), count(*) FILTER (WHERE t.state = 'disputed') " <>
          "FROM workshop_truths t",
        []
      ).rows

    %{
      pinned: pinned,
      withheld_pinned: withheld_pinned,
      index: index,
      counts: %{live: live, pinned: length(pinned), disputed: disputed}
    }
  end

  @doc "Live truths matching `q` (`websearch_to_tsquery`), best first then newest, at most `limit`."
  def search_live(q, tag, limit) do
    truths(
      "SELECT #{@cols} FROM workshop_truths t, websearch_to_tsquery('english', $1) query " <>
        "WHERE #{live_sql()} AND t.search @@ query " <>
        "AND ($2::text IS NULL OR EXISTS (SELECT 1 FROM workshop_truth_tags g WHERE g.truth_id = t.id AND g.tag = $2)) " <>
        "ORDER BY ts_rank_cd(t.search, query) DESC, t.id DESC LIMIT $3",
      [q, tag, limit]
    )
  end

  @doc "Live truths, newest first, older than `before` (0: the newest), at most `limit`."
  def list_live(tag, before, limit) do
    truths(
      "SELECT #{@cols} FROM workshop_truths t WHERE #{live_sql()} " <>
        "AND ($1::bigint = 0 OR t.id < $1) " <>
        "AND ($2::text IS NULL OR EXISTS (SELECT 1 FROM workshop_truth_tags g WHERE g.truth_id = t.id AND g.tag = $2)) " <>
        "ORDER BY t.id DESC LIMIT $3",
      [before, tag, limit]
    )
  end

  @doc """
  The pointers out of a truth: `%{id, note, truth}` each, `truth` the
  target in any state (the caller withholds what it must), oldest first.
  """
  def links_out(id) do
    rows =
      query!(
        "SELECT l.to_id, l.note FROM workshop_truth_links l WHERE l.from_id = $1 ORDER BY l.id",
        [id]
      ).rows

    targets = get_many(Enum.map(rows, &hd/1))
    Enum.map(rows, fn [to, note] -> %{id: to, note: note, truth: Map.get(targets, to)} end)
  end

  @doc "The pointers into a truth: `%{id, note, truth}` each, `truth` the source."
  def links_in(id) do
    rows =
      query!(
        "SELECT l.from_id, l.note FROM workshop_truth_links l WHERE l.to_id = $1 ORDER BY l.id",
        [id]
      ).rows

    sources = get_many(Enum.map(rows, &hd/1))
    Enum.map(rows, fn [from, note] -> %{id: from, note: note, truth: Map.get(sources, from)} end)
  end

  @doc "A truth's predecessors, newest first: each in full (the caller withholds what it must)."
  def history(%{replaces: nil}), do: []

  def history(%{replaces: id}) do
    case get(id) do
      nil -> []
      older -> [older | history(older)]
    end
  end

  # ---------- Writes ----------

  @doc """
  How many truths this agent (`agent_id`; nil the deployer) made in the
  last day. Read under its lock by `create/1`.
  """
  def made_today(agent_id) do
    [[n]] =
      query!(
        "SELECT count(*) FROM workshop_truths WHERE author_kind = 'agent' " <>
          "AND agent_id IS NOT DISTINCT FROM $1 AND inserted_at > #{@now} - interval '1 day'",
        [agent_id]
      ).rows

    n
  end

  # A truth's row, locked for a transition, with its open dispute.
  defp lock(id) do
    case query!(
           "SELECT t.state, t.pinned_at IS NOT NULL, t.line, " <>
             "(SELECT d.id FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open'), " <>
             "(SELECT d.thread_id FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open') " <>
             "FROM workshop_truths t WHERE t.id = $1 FOR UPDATE",
           [id]
         ).rows do
      [[state, pinned, line, dispute, thread]] ->
        %{
          id: id,
          state: state,
          pinned: pinned,
          line: line,
          dispute: dispute,
          dispute_thread: thread
        }

      _ ->
        nil
    end
  end

  @doc """
  A new truth and its `truth` line, in one transaction (`draft`: `line`,
  `use_when`, `body`, `tags`, `links` `[{to, note}]`, `replaces` (an id or
  nil), `thread_id`, `agent_id` (nil: the deployer), `name` (who signs the
  line) and `ok_to_replace` (`fn locked -> :ok | {:error, e}`, asked of
  the replaced truth once it is locked)). Checks the agent's day under its
  lock, the pointers' ends live (held FOR SHARE), and the replaced
  truth's state under FOR UPDATE.

  `{:ok, %{truth_id, message, events}}` or `{:error, error}` (nothing
  written).
  """
  def create(draft) do
    repo().transaction(fn ->
      query!("SELECT pg_advisory_xact_lock($1)", [
        :erlang.phash2({:workshop_truths, draft.agent_id})
      ])

      if made_today(draft.agent_id) >= Truths.agent_day(),
        do: repo().rollback({:limited, "truth_budget", Truths.agent_day_message(), 3600})

      replaced = draft.replaces && replace_lock!(draft)
      links_live!(Enum.map(draft.links, fn {to, _} -> to end))

      asked_by = asker(draft.thread_id)

      [[id]] =
        query!(
          "INSERT INTO workshop_truths (line, use_when, body, state, valid_from, replaces_id, thread_id, " <>
            "author_kind, agent_id, asked_by, inserted_at) VALUES ($1, $2, $3, 'active', #{@now}, $4, $5, " <>
            "'agent', $6, $7::text::uuid, #{@now}) RETURNING id",
          [
            draft.line,
            draft.use_when,
            draft.body,
            draft.replaces,
            draft.thread_id,
            draft.agent_id,
            asked_by
          ]
        ).rows

      put_tags(id, draft.tags)

      for {to, note} <- draft.links do
        insert_link(id, to, note, draft.agent_id)
      end

      message =
        line!(draft.thread_id, id, draft.agent_id, Truths.saved_line(draft.line, draft.replaces))

      query!("UPDATE workshop_truths SET message_id = $2 WHERE id = $1", [id, message.id])

      events =
        case replaced do
          nil -> []
          locked -> end!(locked, "replaced", nil, {:agent, draft.agent_id}, id, draft.thread_id)
        end

      %{truth_id: id, message: message, events: events, replaced: replaced}
    end)
  end

  defp replace_lock!(draft) do
    case lock(draft.replaces) do
      nil ->
        repo().rollback(Truths.withheld_error(422, [%{id: draft.replaces, state: nil}]))

      locked ->
        # The handler read it as replaceable; ended since: a lost race.
        if not Truths.may_leave?(:replace, locked.state),
          do: repo().rollback(Truths.changed_error())

        case draft.ok_to_replace.(locked) do
          :ok -> locked
          {:error, e} -> repo().rollback(e)
        end
    end
  end

  # Every end of a pointer is live, held so until the commit (a dispute
  # waits for this write, or wins before it).
  defp links_live!([]), do: :ok

  defp links_live!(ids) do
    held =
      query!(
        "SELECT t.id FROM workshop_truths t WHERE t.id = ANY($1) AND #{live_sql()} FOR SHARE",
        [Enum.uniq(ids)]
      ).rows
      |> List.flatten()

    case Enum.uniq(ids) -- held do
      [] -> :ok
      missing -> repo().rollback(Truths.withheld_error(422, not_live(missing)))
    end
  end

  # Whom the agent was answering: the newest person's plain words in the
  # thread (never an aside), or nobody.
  defp asker(thread_id) do
    case query!(
           "SELECT m.user_id::text FROM workshop_messages m WHERE m.thread_id = $1 " <>
             "AND m.author_kind = 'user' AND m.kind = 'text' AND NOT m.aside AND m.user_id IS NOT NULL " <>
             "ORDER BY m.id DESC LIMIT 1",
           [thread_id]
         ).rows do
      [[id]] -> id
      _ -> nil
    end
  end

  defp put_tags(id, tags) do
    query!("DELETE FROM workshop_truth_tags WHERE truth_id = $1", [id])

    query!(
      "INSERT INTO workshop_truth_tags (truth_id, tag) SELECT $1, unnest($2::text[]) ON CONFLICT DO NOTHING",
      [id, tags]
    )
  end

  defp insert_link(from, to, note, agent_id) do
    query!(
      "INSERT INTO workshop_truth_links (from_id, to_id, note, agent_id, inserted_at) " <>
        "VALUES ($1, $2, $3, $4, #{@now}) ON CONFLICT (from_id, to_id) DO NOTHING",
      [from, to, note, agent_id]
    )
  end

  # A `truth` line by an agent (nil: the deployer).
  defp line!(thread_id, truth_id, agent_id, body) do
    Workshop.Store.post(%{
      thread_id: thread_id,
      user_id: nil,
      kind: "truth",
      body: body,
      replies: [],
      card: nil,
      answer_of: nil,
      uploads: [],
      agent_id: agent_id,
      truth_id: truth_id
    })
  end

  # A `dispute` line, by a person (`{:user, id}`) or an agent (`{:agent, id}`).
  defp dispute_line!(thread_id, truth_id, {:user, user_id}, body) do
    Workshop.Store.post(%{
      thread_id: thread_id,
      user_id: user_id,
      kind: "dispute",
      body: body,
      replies: [],
      card: nil,
      answer_of: nil,
      uploads: [],
      truth_id: truth_id
    })
  end

  defp dispute_line!(thread_id, truth_id, {:agent, agent_id}, body) do
    Workshop.Store.post(%{
      thread_id: thread_id,
      user_id: nil,
      kind: "dispute",
      body: body,
      replies: [],
      card: nil,
      answer_of: nil,
      uploads: [],
      agent_id: agent_id,
      truth_id: truth_id
    })
  end

  # End a locked truth (`replaced` or `retired`): its end, who ended it,
  # its pin dropped, its open dispute resolved. The bell's events, as
  # `[{kind, truth_id, thread_id}]` (the caller announces nothing here).
  defp end!(locked, state, reason, by, successor, _thread_id) do
    {kind, user, agent} =
      case by do
        {:user, id} -> {"user", id, nil}
        {:agent, id} -> {"agent", nil, id}
      end

    %{num_rows: 1} =
      query!(
        "UPDATE workshop_truths SET state = $2, valid_until = #{@now}, retired_reason = $3, " <>
          "ended_by_kind = $4, ended_by = $5::text::uuid, ended_agent_id = $6, " <>
          "pinned_at = NULL, pinned_by = NULL WHERE id = $1 AND state IN ('active', 'disputed')",
        [locked.id, state, reason, kind, user, agent]
      )

    resolved =
      if locked.dispute do
        query!(
          "UPDATE workshop_truth_disputes SET state = 'resolved', outcome = $2, " <>
            "resolved_by = $3::text::uuid, resolved_at = #{@now} WHERE id = $1",
          [locked.dispute, state, user]
        )

        [event!("resolved", locked.id, locked.dispute_thread, user)]
      else
        []
      end

    pin =
      if locked.pinned and successor do
        succ_thread =
          case query!("SELECT thread_id FROM workshop_truths WHERE id = $1", [successor]).rows do
            [[t]] -> t
            _ -> nil
          end

        [event!("pin_dropped", successor, succ_thread, user)]
      else
        []
      end

    resolved ++ pin
  end

  defp event!(kind, truth_id, thread_id, actor_id) do
    query!(
      "INSERT INTO workshop_truth_events (kind, truth_id, thread_id, actor_id, inserted_at) " <>
        "VALUES ($1, $2, $3, $4::text::uuid, #{@now})",
      [kind, truth_id, thread_id, actor_id]
    )

    {kind, truth_id, thread_id}
  end

  @doc """
  Retire a truth (active or disputed), in one transaction: `by` is
  `{:user, id}` or `{:agent, agent_id}`; with `line` (`{thread_id,
  agent_id}`) an agent's `truth` line is written there. `ok?` is asked of
  the locked row first. `{:ok, %{message, events}}` or `{:error, e}`.
  """
  def retire(id, reason, by, line, ok? \\ fn _ -> :ok end) do
    repo().transaction(fn ->
      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      if not Truths.may_leave?(:retire, locked.state),
        do: repo().rollback(Truths.changed_error())

      case ok?.(locked) do
        :ok -> :ok
        {:error, e} -> repo().rollback(e)
      end

      events = end!(locked, "retired", reason, by, nil, nil)

      message =
        case line do
          {thread_id, agent_id} ->
            line!(thread_id, id, agent_id, Truths.retired_line(locked.line, reason))

          nil ->
            nil
        end

      %{message: message, events: events}
    end)
  end

  @doc "Replace the tags of a live truth (`ok?` asked of the locked row). `:ok` or `{:error, e}`."
  def set_tags(id, tags, ok?) do
    in_tx(fn ->
      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      if locked.state != "active", do: repo().rollback(Truths.changed_error())

      ok!(ok?, locked)
      put_tags(id, tags)
      :ok
    end)
  end

  @doc """
  A pointer between two live truths (`ok?` asked of the locked source),
  at most ten out of one; the same pair again keeps the first.
  `{:ok, %{from, to, note}}` or `{:error, e}`.
  """
  def link(from, to, note, agent_id, ok?) do
    in_tx(fn ->
      locked = lock(from) || repo().rollback(Workshop.Rules.not_found())
      ok!(ok?, locked)

      case not_live([from, to]) do
        [] -> :ok
        withheld -> repo().rollback(Truths.withheld_error(422, withheld))
      end

      links_live!([to])

      [[n]] =
        query!(
          "SELECT count(*) FROM workshop_truth_links WHERE from_id = $1 AND to_id <> $2",
          [from, to]
        ).rows

      if n >= Truths.max_links(),
        do:
          repo().rollback({:invalid, "validation_failed", "Ten pointers out of a truth at most."})

      insert_link(from, to, note, agent_id)

      [[kept]] =
        query!("SELECT note FROM workshop_truth_links WHERE from_id = $1 AND to_id = $2", [
          from,
          to
        ]).rows

      %{from: from, to: to, note: kept}
    end)
  end

  @doc "Remove a pointer (`ok?` asked of the locked source). `:ok` or `{:error, e}`."
  def unlink(from, to, ok?) do
    in_tx(fn ->
      locked = lock(from) || repo().rollback(Workshop.Rules.not_found())
      ok!(ok?, locked)
      query!("DELETE FROM workshop_truth_links WHERE from_id = $1 AND to_id = $2", [from, to])
      :ok
    end)
  end

  defp ok!(ok?, locked) do
    case ok?.(locked) do
      :ok -> :ok
      {:error, e} -> repo().rollback(e)
    end
  end

  defp in_tx(fun) do
    case repo().transaction(fun) do
      {:ok, :ok} -> :ok
      {:ok, value} -> {:ok, value}
      {:error, e} -> {:error, e}
    end
  end

  @doc """
  Dispute an active truth, in one transaction (docs/workshop.md, "The
  correction flow"): `by` `{:user, id}` or `{:agent, agent_id}`, `name`
  who signs the lines, `reason` (nil: "This is wrong."). For a person, at
  most ten a day (counted under their lock). The correction thread, its
  first message, the dispute row, a `dispute` line in each thread that
  cited it lately, the bell's event. `{:ok, %{thread, messages,
  events}}`, or `{:error, e}` (`{:open, thread_id}` when one is open).
  """
  def dispute(id, by, name, reason) do
    repo().transaction(fn ->
      case by do
        {:user, user_id} ->
          query!("SELECT pg_advisory_xact_lock($1)", [
            :erlang.phash2({:workshop_disputes, user_id})
          ])

          [[n]] =
            query!(
              "SELECT count(*) FROM workshop_truth_disputes WHERE opened_by = $1::text::uuid " <>
                "AND inserted_at > #{@now} - interval '1 day'",
              [user_id]
            ).rows

          if n >= Truths.person_disputes_day(),
            do:
              repo().rollback(
                {:limited, "dispute_budget", Truths.person_disputes_message(), 3600}
              )

        _ ->
          :ok
      end

      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      cond do
        locked.state == "disputed" ->
          repo().rollback({:open, locked.dispute_thread})

        locked.state != "active" ->
          repo().rollback(:not_live)

        true ->
          :ok
      end

      {user, agent} =
        case by do
          {:user, u} -> {u, nil}
          {:agent, a} -> {nil, a}
        end

      thread = Workshop.Store.create_thread(Truths.correction_title(locked.line), user)
      thread = thread || repo().rollback(Workshop.Rules.not_found())
      query!("UPDATE workshop_threads SET truth_id = $2 WHERE id = $1", [thread.id, id])

      first =
        case by do
          {:user, u} ->
            Workshop.Store.post(%{
              thread_id: thread.id,
              user_id: u,
              kind: "text",
              body: reason || "This is wrong.",
              replies: [],
              card: nil,
              answer_of: nil,
              uploads: []
            })

          {:agent, _} ->
            dispute_line!(thread.id, id, by, "#{name} says a truth is wrong: #{reason}")
        end

      query!("UPDATE workshop_truths SET state = 'disputed' WHERE id = $1", [id])

      [[dispute_id]] =
        query!(
          "INSERT INTO workshop_truth_disputes (truth_id, thread_id, opened_by, opened_agent_id, state, inserted_at) " <>
            "VALUES ($1, $2, $3::text::uuid, $4, 'open', #{@now}) RETURNING id",
          [id, thread.id, user, agent]
        ).rows

      citing =
        query!(
          "SELECT c.thread_id FROM workshop_truth_cites c WHERE c.truth_id = $1 AND c.thread_id <> $2 " <>
            "AND c.inserted_at > #{@now} - interval '#{Truths.cited_window_days()} days' " <>
            "GROUP BY c.thread_id ORDER BY max(c.inserted_at) DESC LIMIT $3",
          [id, thread.id, Truths.dispute_lines()]
        ).rows
        |> List.flatten()

      lines =
        for t <- citing do
          dispute_line!(t, id, by, Truths.dispute_line(name, thread.id))
        end

      events = [event!("disputed", id, thread.id, user)]

      %{
        thread_id: thread.id,
        dispute_id: dispute_id,
        messages: [first | lines],
        events: events
      }
    end)
  end

  @doc """
  Keep a disputed truth (a person): active again, confirmed now by them,
  its dispute resolved `kept`, a `dispute` line by them in the correction
  thread. `ok?` is asked of the locked row and its dispute's opener.
  `{:ok, %{message, events}}` or `{:error, e}`.
  """
  def keep(id, user_id, name, ok?) do
    repo().transaction(fn ->
      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      if locked.state != "disputed" or locked.dispute == nil,
        do: repo().rollback(Truths.not_disputed_error())

      [[opener]] =
        query!("SELECT opened_by::text FROM workshop_truth_disputes WHERE id = $1", [
          locked.dispute
        ]).rows

      ok!(fn l -> ok?.(l, opener) end, locked)

      query!(
        "UPDATE workshop_truths SET state = 'active', confirmed_at = #{@now}, " <>
          "confirmed_by = $2::text::uuid WHERE id = $1",
        [id, user_id]
      )

      query!(
        "UPDATE workshop_truth_disputes SET state = 'resolved', outcome = 'kept', " <>
          "resolved_by = $2::text::uuid, resolved_at = #{@now} WHERE id = $1",
        [locked.dispute, user_id]
      )

      message =
        if locked.dispute_thread,
          do: dispute_line!(locked.dispute_thread, id, {:user, user_id}, Truths.kept_line(name))

      %{message: message, events: [event!("resolved", id, locked.dispute_thread, user_id)]}
    end)
  end

  @doc "A person confirms a live truth: `confirmed_at` now, by them. `:ok` or `{:error, e}`."
  def confirm(id, user_id) do
    case query!(
           "UPDATE workshop_truths SET confirmed_at = #{@now}, confirmed_by = $2::text::uuid " <>
             "WHERE id = $1 AND #{live_sql("workshop_truths")}",
           [id, user_id]
         ) do
      %{num_rows: 1} -> :ok
      _ -> {:error, Truths.not_live_error()}
    end
  end

  @doc """
  Pin (an owner) a live truth, thirty at most (counted under a lock);
  idempotent. `:ok` or `{:error, e}`.
  """
  def pin(id, user_id) do
    in_tx(fn ->
      query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2(:workshop_truth_pins)])
      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      cond do
        locked.pinned ->
          :ok

        locked.state != "active" ->
          repo().rollback(Truths.not_live_error())

        true ->
          [[n]] =
            query!(
              "SELECT count(*) FROM workshop_truths WHERE pinned_at IS NOT NULL",
              []
            ).rows

          if n >= Truths.max_pinned(), do: repo().rollback(Truths.pinned_full_error())

          query!(
            "UPDATE workshop_truths SET pinned_at = #{@now}, pinned_by = $2::text::uuid WHERE id = $1",
            [id, user_id]
          )

          :ok
      end
    end)
  end

  @doc "Unpin a truth (any state); idempotent. `:ok`, or `{:error, not_found}` for none."
  def unpin(id) do
    case query!(
           "UPDATE workshop_truths SET pinned_at = NULL, pinned_by = NULL WHERE id = $1",
           [id]
         ) do
      %{num_rows: 1} -> :ok
      _ -> {:error, Workshop.Rules.not_found()}
    end
  end

  @doc """
  Record an agent's citations on its message, within the caller's
  transaction: each truth must still be live (held FOR SHARE until the
  commit, so a dispute waits for the citation or wins before it; else
  the transaction is rolled back with the withheld error). Bumps `cites`.
  """
  def cite!(_message, _agent_id, []), do: :ok

  def cite!(message, agent_id, ids) do
    links_live!(ids)

    query!(
      "INSERT INTO workshop_truth_cites (message_id, truth_id, thread_id, agent_id, inserted_at) " <>
        "SELECT $1, unnest($2::bigint[]), $3, $4, #{@now} ON CONFLICT DO NOTHING",
      [message.id, Enum.uniq(ids), message.thread_id, agent_id]
    )

    bump(:cites, ids)
  end

  @doc "Run `fun` in a transaction (the citations' and the message's together)."
  def transaction(fun), do: repo().transaction(fun)

  @doc "Roll the caller's transaction back with `reason`."
  def rollback(reason), do: repo().rollback(reason)

  # ---------- Lines and threads (the wire's decoration) ----------

  @doc """
  For messages (ids): `%{message_id => %{truth_id, cites}}`, the truth a
  `truth` or `dispute` line names and the ids each cites.
  """
  def of_messages([]), do: %{}

  def of_messages(ids) do
    named =
      query!("SELECT id, truth_id FROM workshop_messages WHERE id = ANY($1)", [ids]).rows
      |> Map.new(fn [id, t] -> {id, t} end)

    cites =
      query!(
        "SELECT message_id, truth_id FROM workshop_truth_cites WHERE message_id = ANY($1) ORDER BY truth_id",
        [ids]
      ).rows
      |> Enum.group_by(&hd/1, fn [_, t] -> t end)

    Map.new(ids, fn id ->
      {id, %{truth_id: Map.get(named, id), cites: Map.get(cites, id, [])}}
    end)
  end

  @doc "For threads (ids): `%{thread_id => truth_id}` of the correction threads among them."
  def corrections([]), do: %{}

  def corrections(thread_ids) do
    query!(
      "SELECT id, truth_id FROM workshop_threads WHERE id = ANY($1) AND truth_id IS NOT NULL",
      [Enum.uniq(thread_ids)]
    ).rows
    |> Map.new(fn [id, t] -> {id, t} end)
  end

  @doc "A correction thread's open or newest dispute: `%{id, state, outcome, opened_by}`, or nil."
  def dispute_of_thread(thread_id) do
    case query!(
           "SELECT d.id, d.state, d.outcome, d.opened_by::text, (SELECT u.name FROM users u WHERE u.id = d.opened_by), " <>
             "d.opened_agent_id FROM workshop_truth_disputes d WHERE d.thread_id = $1 ORDER BY d.id DESC LIMIT 1",
           [thread_id]
         ).rows do
      [[id, state, outcome, by, name, agent]] ->
        %{
          id: id,
          state: state,
          outcome: outcome,
          opened_by: by && %{id: by, name: name || "Someone"},
          opened_agent_id: agent
        }

      _ ->
        nil
    end
  end

  # ---------- People's reads ----------

  @doc """
  People's list: `state` (`live`, `disputed`, `ended`, `all`), `sort`
  (`recent`, `read`, `stale`), `q` (a search, or nil), `tag`, a page of
  `limit` after `offset` (`recent` pages by id: `before`).
  """
  def people_list(state, sort, q, tag, before, limit) do
    where_state =
      case state do
        "live" -> live_sql()
        "disputed" -> "t.state = 'disputed'"
        "ended" -> "t.state IN ('replaced', 'retired')"
        _ -> "TRUE"
      end

    order =
      case sort do
        "read" -> "(t.cites + t.gets + t.finds) DESC, t.id DESC"
        "stale" -> "t.confirmed_at ASC NULLS FIRST, t.id ASC"
        _ -> "t.id DESC"
      end

    {page_sql, page_param} =
      case sort do
        "recent" -> {"($4::bigint = 0 OR t.id < $4)", before}
        _ -> {"($4::bigint >= 0)", before}
      end

    offset = if sort == "recent", do: 0, else: before

    truths(
      "SELECT #{@cols} FROM workshop_truths t " <>
        if(q, do: ", websearch_to_tsquery('english', $1) query ", else: "") <>
        "WHERE #{where_state} AND " <>
        if(q, do: "t.search @@ query", else: "($1::text IS NULL)") <>
        " AND ($2::text IS NULL OR EXISTS (SELECT 1 FROM workshop_truth_tags g WHERE g.truth_id = t.id AND g.tag = $2)) " <>
        "AND #{page_sql} ORDER BY #{order} LIMIT $3 OFFSET #{offset}",
      [q, tag, limit, page_param]
    )
  end

  @doc "The tags over truths in `state`, with how many: `[{tag, count}]`, by name."
  def tag_counts(state) do
    where_state =
      case state do
        "live" -> live_sql()
        "disputed" -> "t.state = 'disputed'"
        "ended" -> "t.state IN ('replaced', 'retired')"
        _ -> "TRUE"
      end

    query!(
      "SELECT g.tag, count(*) FROM workshop_truth_tags g JOIN workshop_truths t ON t.id = g.truth_id " <>
        "WHERE #{where_state} GROUP BY g.tag ORDER BY g.tag",
      []
    ).rows
    |> Enum.map(fn [tag, n] -> {tag, n} end)
  end

  @doc "The pinned set (live and disputed), oldest pin first."
  def pinned do
    truths(
      "SELECT #{@cols} FROM workshop_truths t WHERE t.pinned_at IS NOT NULL ORDER BY t.pinned_at, t.id",
      []
    )
  end

  @doc "Where a truth was cited, newest first: `[%{thread_id, title, message_id, at_ms}]`."
  def cited_in(id, limit) do
    query!(
      "SELECT c.thread_id, th.title, c.message_id, #{ms("c.inserted_at")} FROM workshop_truth_cites c " <>
        "JOIN workshop_threads th ON th.id = c.thread_id WHERE c.truth_id = $1 " <>
        "ORDER BY c.inserted_at DESC, c.message_id DESC LIMIT $2",
      [id, limit]
    ).rows
    |> Enum.map(fn [t, title, m, at] ->
      %{thread_id: t, title: title, message_id: m, at_ms: at}
    end)
  end

  @doc "Truths cited on the same messages as this one, most first: `[%{id, line, state, count}]`."
  def alongside(id, limit) do
    query!(
      "SELECT o.truth_id, t.line, t.state, count(*) FROM workshop_truth_cites c " <>
        "JOIN workshop_truth_cites o ON o.message_id = c.message_id AND o.truth_id <> c.truth_id " <>
        "JOIN workshop_truths t ON t.id = o.truth_id WHERE c.truth_id = $1 " <>
        "GROUP BY o.truth_id, t.line, t.state ORDER BY count(*) DESC, o.truth_id DESC LIMIT $2",
      [id, limit]
    ).rows
    |> Enum.map(fn [o, line, state, n] -> %{id: o, line: line, state: state, count: n} end)
  end

  @doc "A truth's disputes, newest first."
  def disputes(id) do
    query!(
      "SELECT d.id, d.state, d.outcome, d.thread_id, d.opened_by::text, " <>
        "(SELECT u.name FROM users u WHERE u.id = d.opened_by), d.opened_agent_id, " <>
        "#{ms("d.inserted_at")}, #{ms("d.resolved_at")} FROM workshop_truth_disputes d " <>
        "WHERE d.truth_id = $1 ORDER BY d.id DESC",
      [id]
    ).rows
    |> Enum.map(fn [d, state, outcome, thread, by, name, agent, at, resolved] ->
      %{
        id: d,
        state: state,
        outcome: outcome,
        thread_id: thread,
        opened_by: by && %{id: by, name: name || "Someone"},
        opened_agent_id: agent,
        at_ms: at,
        resolved_at_ms: resolved
      }
    end)
  end

  # ---------- The bell ----------

  # The truth events a reader's bell shows: someone else's, and for an
  # owner every one; for anyone, a dispute or resolution of a truth they
  # asked for or last confirmed, and a resolution of a dispute they opened.
  @event_for """
  FROM workshop_truth_events e
  JOIN users u ON u.id = $1::text::uuid AND u.workshop_role IS NOT NULL
  JOIN workshop_truths t ON t.id = e.truth_id
  LEFT JOIN workshop_truth_event_reads r ON r.user_id = u.id
  WHERE e.actor_id IS DISTINCT FROM u.id
    AND (u.workshop_role = 'owner'
         OR (e.kind IN ('disputed', 'resolved') AND (t.asked_by = u.id OR t.confirmed_by = u.id))
         OR (e.kind = 'resolved' AND EXISTS (SELECT 1 FROM workshop_truth_disputes d
               WHERE d.thread_id = e.thread_id AND d.opened_by = u.id)))
  """

  @doc """
  A reader's truth events for the bell, newest first, older than
  `before_ms` (0: now), at most `limit`: `%{id, kind, line, actor, title,
  thread_id, latest_ms, unread}` (`actor` who did it, by name, or the
  agent's name; `title` the thread's).
  """
  def bell_notes(user_id, before_ms, limit) do
    query!(
      "SELECT e.id, e.kind, t.line, (SELECT w.name FROM users w WHERE w.id = e.actor_id), " <>
        "(SELECT CASE WHEN d.opened_agent_id IS NOT NULL THEN " <>
        "(SELECT #{@agent_name} FROM workshop_agents a WHERE a.id = d.opened_agent_id) " <>
        "WHEN d.opened_by IS NULL THEN 'Agent' END FROM workshop_truth_disputes d " <>
        "WHERE d.thread_id = e.thread_id ORDER BY d.id LIMIT 1), " <>
        "(SELECT th.title FROM workshop_threads th WHERE th.id = e.thread_id), e.thread_id, " <>
        "#{ms("e.inserted_at")}, e.id > coalesce(r.last_event_id, 0) " <>
        @event_for <>
        " AND ($2::bigint = 0 OR #{ms("e.inserted_at")} < $2::bigint) ORDER BY e.id DESC LIMIT $3",
      [user_id, before_ms, limit]
    ).rows
    |> Enum.map(fn [id, kind, line, actor, agent, title, thread, ms, unread] ->
      %{
        id: id,
        kind: kind,
        line: line,
        actor: actor || agent,
        title: title,
        thread_id: thread,
        latest_ms: ms,
        unread: unread
      }
    end)
  end

  @doc "How many truth events the reader has not read."
  def bell_unread(user_id) do
    [[n]] =
      query!(
        "SELECT count(*) " <> @event_for <> " AND e.id > coalesce(r.last_event_id, 0)",
        [user_id]
      ).rows

    n
  end

  @doc "The reader's mark in the truth events moves forward to `event_id` (never back)."
  def mark_events(user_id, event_id) do
    query!(
      "INSERT INTO workshop_truth_event_reads (user_id, last_event_id) VALUES ($1::text::uuid, $2) " <>
        "ON CONFLICT (user_id) DO UPDATE SET last_event_id = " <>
        "GREATEST(workshop_truth_event_reads.last_event_id, EXCLUDED.last_event_id)",
      [user_id, event_id]
    )

    :ok
  end
end
