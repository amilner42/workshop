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

  **Lock order**: a write that touches both locks the truths' rows first
  (`FOR UPDATE`, or `FOR SHARE` for a citation or a pointer's end), then
  the threads' (a line's `last_message_at`, a builder's ownership), so a
  citation and a dispute never wait on each other in a cycle.

  **Lines** (`truth`, `dispute`) are written through
  `Workshop.Store.post_budgeted/2`, the guarded write every agent message
  takes: the store's budget, and a builder's line only while it is active
  and owns the thread, checked under the thread's lock; else nothing is
  written.
  """

  require Logger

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

  @cols """
  t.id, t.line, t.use_when, t.body, t.state, t.replaces_id,
  (SELECT n.id FROM workshop_truths n WHERE n.replaces_id = t.id),
  t.retired_reason, t.thread_id, t.message_id, t.author_kind, t.agent_id,
  (coalesce((SELECT u.name FROM users u WHERE u.id = t.author_person), 'Someone') || '''s agent'),
  t.asked_by::text, (SELECT u.name FROM users u WHERE u.id = t.asked_by),
  (extract(epoch from t.inserted_at) * 1000)::bigint,
  (extract(epoch from t.confirmed_at) * 1000)::bigint,
  t.confirmed_by::text, (SELECT u.name FROM users u WHERE u.id = t.confirmed_by), t.confirmed_role,
  (extract(epoch from t.reviewed_at) * 1000)::bigint,
  t.pinned_at IS NOT NULL,
  (extract(epoch from t.valid_until) * 1000)::bigint,
  t.boots, t.finds, t.gets, t.cites,
  coalesce((SELECT array_agg(g.tag ORDER BY g.tag) FROM workshop_truth_tags g WHERE g.truth_id = t.id), '{}'),
  (SELECT d.thread_id FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open'),
  t.author_person::text, t.asked_message_id, t.builder_cites,
  (SELECT count(DISTINCT c.thread_id) FROM workshop_truth_cites c WHERE c.truth_id = t.id AND c.by_kind = 'deployer'),
  (SELECT d.opened_by::text FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open')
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
         confirmed_role,
         reviewed_ms,
         pinned,
         ended_ms,
         boots,
         finds,
         gets,
         cites,
         tags,
         correction_thread_id,
         agent_user_id,
         asked_message_id,
         builder_cites,
         deployer_threads,
         disputer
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
      agent_user_id: agent_user_id,
      asked_by: asked_by && %{id: asked_by, name: asked_name || "Someone"},
      asked_message_id: asked_message_id,
      created_ms: created_ms,
      confirmed_ms: confirmed_ms,
      confirmed_by:
        confirmed_by &&
          %{id: confirmed_by, name: confirmed_name || "Someone", role: confirmed_role},
      confirmed_role: confirmed_role,
      reviewed_ms: reviewed_ms,
      reviewed: reviewed_ms != nil,
      pinned: pinned,
      ended_ms: ended_ms,
      reads: %{boots: boots, finds: finds, gets: gets, cites: cites, builder_cites: builder_cites},
      deployer_threads: deployer_threads,
      tags: tags || [],
      correction_thread_id: correction_thread_id,
      # The person who opened its open dispute (nil: none, or the deployer's)
      disputer: disputer,
      flags: []
    }
  end

  defp truths(sql, params) do
    rows = query!(sql, params).rows |> Enum.map(&truth_map/1)
    flags = flags_of(Enum.map(rows, & &1.id))
    Enum.map(rows, &%{&1 | flags: Map.get(flags, &1.id, [])})
  end

  # The open flags of truths: `%{truth_id => [%{id, agent_id, name, reason, at_ms}]}`.
  defp flags_of([]), do: %{}

  defp flags_of(ids) do
    query!(
      "SELECT d.truth_id, d.id, d.opened_agent_id, " <>
        "(coalesce((SELECT u.name FROM users u WHERE u.id = d.opened_person), 'Someone') || '''s agent'), " <>
        "d.reason, #{ms("d.inserted_at")} FROM workshop_truth_disputes d " <>
        "WHERE d.truth_id = ANY($1) AND d.state = 'flagged' ORDER BY d.id",
      [ids]
    ).rows
    |> Enum.group_by(&hd/1, fn [_, id, agent, name, reason, at] ->
      %{id: id, agent_id: agent, name: name || "Someone's agent", reason: reason, at_ms: at}
    end)
  end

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

  @doc """
  Of `ids`, those an agent may not lean on (not live, or not there), as
  `%{id, state, replaced_by}`; [] when every one is live.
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

  @doc """
  Bump a read counter (`boots`, `finds`, `gets`, `cites`) by one on each
  truth, best-effort: one statement after the read, outside any
  transaction, on the rows no other session holds (`FOR UPDATE SKIP
  LOCKED`, in id order), so two readers never wait on each other or
  deadlock; any error (a read-only database) is logged and ignored. A
  read never fails or slows for its counters.
  """
  def bump(_column, []), do: :ok

  def bump(column, ids) when column in [:boots, :finds, :gets, :cites, :builder_cites] do
    used = if column in [:boots, :builder_cites], do: "", else: ", last_used_at = #{@now}"

    sql =
      "UPDATE workshop_truths SET #{column} = #{column} + 1#{used} WHERE id IN " <>
        "(SELECT id FROM workshop_truths WHERE id = ANY($1) ORDER BY id FOR UPDATE SKIP LOCKED)"

    if repo().in_transaction?() do
      # Inside a write's transaction (a citation): the write holds the rows already.
      query!(sql, [Enum.uniq(ids)])
    else
      try do
        query!(sql, [Enum.uniq(ids)])
      rescue
        e ->
          Logger.warning(
            "workshop truths: a read counter was not bumped (#{Exception.message(e)})"
          )
      end
    end

    :ok
  end

  # ---------- An agent's reads ----------

  # Unreviewed: a builder wrote it and no owner has confirmed it.
  @unreviewed "(t.author_kind = 'builder' AND t.reviewed_at IS NULL)"

  @doc """
  `brief`'s rows: the live pinned truths; the ids of pinned truths now
  disputed; the index (live, unpinned, not unreviewed; `index_cap` at
  most, most cited then newest, each once with its tags) and its per-tag
  counts and `more`; the unreviewed (`unreviewed_cap` at most) and its
  `more`; the counts.
  """
  def brief(index_cap, unreviewed_cap) do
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
      truths(
        "SELECT #{@cols} FROM workshop_truths t WHERE #{live_sql()} AND t.pinned_at IS NULL " <>
          "AND NOT #{@unreviewed} ORDER BY (t.reviewed_at IS NOT NULL) DESC, " <>
          "(SELECT count(DISTINCT c.thread_id) FROM workshop_truth_cites c " <>
          "WHERE c.truth_id = t.id AND c.by_kind = 'deployer') DESC, t.id DESC LIMIT $1",
        [index_cap + 1]
      )

    unreviewed =
      truths(
        "SELECT #{@cols} FROM workshop_truths t WHERE #{live_sql()} AND t.pinned_at IS NULL " <>
          "AND #{@unreviewed} AND t.id IN (SELECT r.id FROM (SELECT x.id, row_number() OVER " <>
          "(PARTITION BY coalesce(x.agent_id::text, x.author_person::text, '') ORDER BY x.id DESC) AS n " <>
          "FROM workshop_truths x WHERE x.state = 'active' AND x.pinned_at IS NULL " <>
          "AND x.author_kind = 'builder' AND x.reviewed_at IS NULL) r WHERE r.n <= $2) " <>
          "ORDER BY t.id DESC LIMIT $1",
        [unreviewed_cap + 1, Truths.brief_unreviewed_each()]
      )

    tags =
      query!(
        "SELECT g.tag, count(*) FROM workshop_truth_tags g JOIN workshop_truths t ON t.id = g.truth_id " <>
          "WHERE #{live_sql()} AND t.pinned_at IS NULL AND NOT #{@unreviewed} GROUP BY g.tag ORDER BY g.tag",
        []
      ).rows
      |> Enum.map(fn [tag, n] -> {tag, n} end)

    [[live, disputed, unreviewed_n, flagged]] =
      query!(
        "SELECT count(*) FILTER (WHERE #{live_sql()}), count(*) FILTER (WHERE t.state = 'disputed'), " <>
          "count(*) FILTER (WHERE #{live_sql()} AND #{@unreviewed}), " <>
          "count(*) FILTER (WHERE #{live_sql()} AND EXISTS (SELECT 1 FROM workshop_truth_disputes d " <>
          "WHERE d.truth_id = t.id AND d.state = 'flagged')) FROM workshop_truths t",
        []
      ).rows

    %{
      pinned: pinned,
      withheld_pinned: withheld_pinned,
      index: Enum.take(index, index_cap),
      index_more: length(index) > index_cap,
      tags: tags,
      unreviewed: Enum.take(unreviewed, unreviewed_cap),
      # More than shown: past the cap, or past an author's ten.
      unreviewed_more: unreviewed_n > min(length(unreviewed), unreviewed_cap),
      counts: %{
        live: live,
        pinned: length(pinned),
        disputed: disputed,
        flagged: flagged,
        unreviewed: unreviewed_n
      }
    }
  end

  # Which unreviewed truths an agent's search or list holds (`scope`):
  # `:all` (it asked for them), or `{:own, agent_id}`: none but the ones
  # this builder wrote itself (nil: the deployer, none at all). A
  # builder's truth no owner has reviewed never meets another agent
  # unasked (docs/workshop.md, "The wire: agents").
  defp scope_sql(n),
    do: "($#{n}::boolean OR NOT #{@unreviewed} OR t.agent_id = $#{n + 1}::bigint)"

  defp scope_params(:all), do: [true, nil]
  defp scope_params({:own, agent_id}), do: [false, agent_id]

  @doc """
  Live truths matching `q` (`websearch_to_tsquery`), best first then
  newest, at most `limit`; a builder's unreviewed ones as `scope` says.
  """
  def search_live(q, tag, limit, scope) do
    truths(
      "SELECT #{@cols} FROM workshop_truths t, websearch_to_tsquery('english', $1) query " <>
        "WHERE #{live_sql()} AND t.search @@ query AND #{scope_sql(4)} " <>
        "AND ($2::text IS NULL OR EXISTS (SELECT 1 FROM workshop_truth_tags g WHERE g.truth_id = t.id AND g.tag = $2)) " <>
        "ORDER BY ts_rank_cd(t.search, query) DESC, t.id DESC LIMIT $3",
      [q, tag, limit | scope_params(scope)]
    )
  end

  @doc """
  Live truths, newest first, older than `before` (0: the newest), at most
  `limit`; a builder's unreviewed ones as `scope` says.
  """
  def list_live(tag, before, limit, scope) do
    truths(
      "SELECT #{@cols} FROM workshop_truths t WHERE #{live_sql()} AND #{scope_sql(4)} " <>
        "AND ($1::bigint = 0 OR t.id < $1) " <>
        "AND ($2::text IS NULL OR EXISTS (SELECT 1 FROM workshop_truth_tags g WHERE g.truth_id = t.id AND g.tag = $2)) " <>
        "ORDER BY t.id DESC LIMIT $3",
      [before, tag, limit | scope_params(scope)]
    )
  end

  @link_by "(coalesce((SELECT u.name FROM users u WHERE u.id = l.by_person), 'Someone') || '''s agent')"

  @doc """
  The pointers out of a truth: `%{id, note, by, truth}` each (`by`: who
  made it, `%{kind, agent_id, name}`; `truth` the target in any state: the
  caller withholds what it must), oldest first.
  """
  def links_out(id) do
    rows =
      query!(
        "SELECT l.to_id, l.note, l.by_kind, l.agent_id, #{@link_by} FROM workshop_truth_links l " <>
          "WHERE l.from_id = $1 ORDER BY l.id",
        [id]
      ).rows

    targets = get_many(Enum.map(rows, &hd/1))

    Enum.map(rows, fn [to, note, kind, agent, name] ->
      %{id: to, note: note, by: by(kind, agent, name), truth: Map.get(targets, to)}
    end)
  end

  @doc "The pointers into a truth: `%{id, note, by, truth}` each, `truth` the source."
  def links_in(id) do
    rows =
      query!(
        "SELECT l.from_id, l.note, l.by_kind, l.agent_id, #{@link_by} FROM workshop_truth_links l " <>
          "WHERE l.to_id = $1 ORDER BY l.id",
        [id]
      ).rows

    sources = get_many(Enum.map(rows, &hd/1))

    Enum.map(rows, fn [from, note, kind, agent, name] ->
      %{id: from, note: note, by: by(kind, agent, name), truth: Map.get(sources, from)}
    end)
  end

  defp by(kind, agent, name),
    do: %{kind: kind, agent_id: agent, name: if(kind == "builder", do: name, else: "Agent")}

  @doc """
  A truth's predecessors, newest first, in one recursive query at most
  `depth` deep: `{truths, more?}` (each in full; the caller withholds
  what it must).
  """
  def history(%{replaces: nil}, _depth), do: {[], false}

  def history(%{replaces: first}, depth) do
    ids =
      query!(
        "WITH RECURSIVE chain(id, replaces_id, depth) AS (" <>
          "SELECT t.id, t.replaces_id, 1 FROM workshop_truths t WHERE t.id = $1 " <>
          "UNION ALL SELECT t.id, t.replaces_id, c.depth + 1 FROM workshop_truths t " <>
          "JOIN chain c ON t.id = c.replaces_id WHERE c.depth <= $2) " <>
          "SELECT id, depth FROM chain ORDER BY depth",
        [first, depth]
      ).rows

    more? = length(ids) > depth
    shown = ids |> Enum.take(depth) |> Enum.map(&hd/1)
    held = get_many(shown)
    {for(id <- shown, t = Map.get(held, id), do: t), more?}
  end

  # ---------- Writes ----------

  # A truth's row, locked for a transition, with its open dispute.
  defp lock(id) do
    case query!(
           "SELECT t.state, t.pinned_at IS NOT NULL, t.line, t.agent_id, t.reviewed_at IS NOT NULL, " <>
             "(SELECT d.id FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open'), " <>
             "(SELECT d.thread_id FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open'), " <>
             "(SELECT d.opened_by::text FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'open') " <>
             "FROM workshop_truths t WHERE t.id = $1 FOR UPDATE",
           [id]
         ).rows do
      [[state, pinned, line, agent_id, reviewed, dispute, thread, opener]] ->
        %{
          id: id,
          state: state,
          pinned: pinned,
          reviewed: reviewed,
          line: line,
          agent_id: agent_id,
          dispute: dispute,
          dispute_thread: thread,
          disputer: opener
        }

      _ ->
        nil
    end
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
  How many truths this agent (`agent_id`; nil the deployer) made in the
  last day, and (a builder) how many of its are live. Read under its lock
  by `create/1`.
  """
  def made(agent_id) do
    [[day, live]] =
      query!(
        "SELECT count(*) FILTER (WHERE inserted_at > #{@now} - interval '1 day'), " <>
          "count(*) FILTER (WHERE state = 'active') FROM workshop_truths " <>
          "WHERE author_kind IN ('deployer', 'builder') AND agent_id IS NOT DISTINCT FROM $1 " <>
          "AND author_kind = CASE WHEN $1::bigint IS NULL THEN 'deployer' ELSE 'builder' END",
        [agent_id]
      ).rows

    {day, live}
  end

  @doc """
  The person who asked, as the agent named them: message `message_id`,
  when it is a person's plain (not an aside) text in `thread_id`; else
  nil.
  """
  def asker(_thread_id, nil), do: nil

  def asker(thread_id, message_id) do
    case query!(
           "SELECT m.user_id::text FROM workshop_messages m WHERE m.id = $1 AND m.thread_id = $2 " <>
             "AND m.author_kind = 'user' AND m.kind = 'text' AND NOT m.aside AND m.user_id IS NOT NULL " <>
             "AND EXISTS (SELECT 1 FROM users u WHERE u.id = m.user_id AND u.workshop_role IS NOT NULL)",
           [message_id, thread_id]
         ).rows do
      [[id]] -> id
      _ -> nil
    end
  end

  @doc """
  A new truth and its `truth` line, in one transaction (`draft`: `line`,
  `use_when`, `body`, `tags`, `links` `[{to, note}]`, `replaces`,
  `thread_id`, `agent_id` (nil: the deployer), `asked` (a message id or
  nil) and `ok_to_replace` (`fn locked -> :ok | {:error, e}`, asked of
  the replaced truth once it is locked)). The agent's day and (a builder)
  its live truths under its lock; the replaced truth FOR UPDATE and the
  pointers' ends FOR SHARE, before the line touches its thread.

  `{:ok, %{truth_id, message, events, replaced}}` or `{:error, error}`.
  """
  def create(draft) do
    repo().transaction(fn ->
      query!("SELECT pg_advisory_xact_lock($1)", [
        :erlang.phash2({:workshop_truths, draft.agent_id})
      ])

      {day, live} = made(draft.agent_id)

      {day_cap, live_cap} =
        if draft.agent_id,
          do: {Truths.builder_day(), Truths.builder_live()},
          else: {Truths.deployer_day(), nil}

      if day >= day_cap,
        do:
          repo().rollback(
            Truths.budget_error(
              "truth_budget",
              "#{day_cap} new truths a day. Try again tomorrow."
            )
          )

      if live_cap && live >= live_cap,
        do:
          repo().rollback(
            Truths.budget_error(
              "truth_budget",
              "#{live_cap} live truths a builder at most. Retire one first."
            )
          )

      # Truths first, all of them in one statement in ascending order, then
      # the thread: the lock order (two crossing saves never deadlock).
      lock_all!(Enum.reject([draft.replaces | Enum.map(draft.links, &elem(&1, 0))], &is_nil/1))
      replaced = draft.replaces && replace_lock!(draft)
      links_live!(Enum.map(draft.links, fn {to, _} -> to end))
      asker = asker(draft.thread_id, draft.asked)

      [[id]] =
        query!(
          "INSERT INTO workshop_truths (line, use_when, body, state, valid_from, replaces_id, thread_id, " <>
            "author_kind, agent_id, author_person, asked_by, asked_message_id, inserted_at) " <>
            "VALUES ($1, $2, $3, 'active', #{@now}, $4, $5, " <>
            "CASE WHEN $6::bigint IS NULL THEN 'deployer' ELSE 'builder' END, $6, " <>
            "(SELECT a.user_id FROM workshop_agents a WHERE a.id = $6), $7::text::uuid, $8, #{@now}) RETURNING id",
          [
            draft.line,
            draft.use_when,
            draft.body,
            draft.replaces,
            draft.thread_id,
            draft.agent_id,
            asker,
            asker && draft.asked
          ]
        ).rows

      put_tags(id, draft.tags)

      for {to, note} <- draft.links, do: insert_link(id, to, note, draft.agent_id)

      message =
        line!(draft.thread_id, id, draft.agent_id, Truths.saved_line(draft.line, draft.replaces))

      query!("UPDATE workshop_truths SET message_id = $2 WHERE id = $1", [id, message.id])

      events =
        case replaced do
          nil -> []
          locked -> end!(locked, "replaced", nil, {:agent, draft.agent_id}, id)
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

        ok!(draft.ok_to_replace, locked)
        locked
    end
  end

  # Every truth a save names, locked in one statement in ascending order.
  defp lock_all!([]), do: :ok

  defp lock_all!(ids) do
    query!(
      "SELECT t.id FROM workshop_truths t WHERE t.id = ANY($1) ORDER BY t.id FOR UPDATE",
      [Enum.uniq(ids)]
    )

    :ok
  end

  # Every end of a pointer (or citation) is live, held so until the commit.
  defp links_live!([]), do: :ok

  defp links_live!(ids) do
    held =
      query!(
        "SELECT t.id FROM workshop_truths t WHERE t.id = ANY($1) AND #{live_sql()} ORDER BY t.id FOR SHARE",
        [Enum.uniq(ids)]
      ).rows
      |> List.flatten()

    case Enum.uniq(ids) -- held do
      [] -> :ok
      missing -> repo().rollback(Truths.withheld_error(422, not_live(missing)))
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
      "INSERT INTO workshop_truth_links (from_id, to_id, note, by_kind, agent_id, by_person, inserted_at) " <>
        "VALUES ($1, $2, $3, $4, $5, (SELECT a.user_id FROM workshop_agents a WHERE a.id = $5), #{@now}) " <>
        "ON CONFLICT (from_id, to_id) DO NOTHING",
      [from, to, note, if(agent_id, do: "builder", else: "deployer"), agent_id]
    )
  end

  # A line through the guarded write (`Workshop.Store.post_budgeted/2`):
  # the store's budget (a person's day too), and a builder's line only in
  # a thread it owns and while it is active, under the thread's lock.
  defp guarded!(draft) do
    check =
      if draft.user_id,
        do: &Workshop.Rules.budget(&1, 0),
        else: &Workshop.Rules.budget(%{&1 | day_messages: 0, day_bytes: 0}, 0)

    case Workshop.Store.post_budgeted(draft, check) do
      {:ok, message} ->
        message

      {:error, :gone} ->
        repo().rollback(
          {:forbidden, "not_your_thread",
           "That thread is another agent's: read it, but do not write in it."}
        )

      {:error, sentence} ->
        repo().rollback({:limited, "workshop_budget", sentence, 3600})
    end
  end

  defp draft(thread_id, truth_id, kind, user_id, agent_id, body) do
    %{
      thread_id: thread_id,
      user_id: user_id,
      kind: kind,
      body: body,
      replies: [],
      card: nil,
      answer_of: nil,
      uploads: [],
      agent_id: agent_id,
      truth_id: truth_id
    }
  end

  # A `truth` line by an agent (nil: the deployer).
  defp line!(thread_id, truth_id, agent_id, body),
    do: guarded!(draft(thread_id, truth_id, "truth", nil, agent_id, body))

  # A `dispute` line, by a person (`{:user, id}`) or the deployer.
  defp dispute_line!(thread_id, truth_id, {:user, user_id}, body),
    do: guarded!(draft(thread_id, truth_id, "dispute", user_id, nil, body))

  defp dispute_line!(thread_id, truth_id, :deployer, body),
    do: guarded!(draft(thread_id, truth_id, "dispute", nil, nil, body))

  # End a locked truth (`replaced` or `retired`): its end, who ended it,
  # its pin dropped, its open dispute resolved. The bell's events.
  defp end!(locked, state, reason, by, successor) do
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

    # Its flags are moot now.
    query!(
      "UPDATE workshop_truth_disputes SET state = 'dismissed' WHERE truth_id = $1 AND state = 'flagged'",
      [locked.id]
    )

    resolved =
      if locked.dispute do
        query!(
          "UPDATE workshop_truth_disputes SET state = 'resolved', outcome = $2, " <>
            "resolved_by = $3::text::uuid, resolved_at = #{@now} WHERE id = $1",
          [locked.dispute, state, user]
        )

        [event!("resolved", locked.id, locked.dispute_thread, by)]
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

        [event!("pin_dropped", successor, succ_thread, by)]
      else
        []
      end

    resolved ++ pin
  end

  # Who did it, as an event row keeps it: a person, the deployer or a
  # builder (and that builder's person, read now, kept for good).
  defp actor({:user, id}), do: {"user", id, nil}
  defp actor({:agent, nil}), do: {"deployer", nil, nil}
  defp actor(:deployer), do: {"deployer", nil, nil}
  defp actor({:agent, agent_id}), do: {"builder", nil, agent_id}
  defp actor({:builder, agent_id}), do: {"builder", nil, agent_id}

  defp event!(kind, truth_id, thread_id, by) do
    {actor_kind, user, agent} = actor(by)

    [[id]] =
      query!(
        "INSERT INTO workshop_truth_events (kind, truth_id, thread_id, actor_id, actor_kind, actor_agent_id, " <>
          "actor_person, inserted_at) VALUES ($1, $2, $3, $4::text::uuid, $5, $6, " <>
          "(SELECT a.user_id FROM workshop_agents a WHERE a.id = $6), #{@now}) RETURNING id",
        [kind, truth_id, thread_id, user, actor_kind, agent]
      ).rows

    {kind, truth_id, thread_id, id}
  end

  @doc """
  Retire a truth (active or disputed), in one transaction: `by` is
  `{:user, id}` or `{:agent, agent_id}`; with `line` (`{thread_id,
  agent_id}`) an agent's `truth` line is written there (guarded). `ok?`
  is asked of the locked row first. `{:ok, %{message, events}}` or
  `{:error, e}`.
  """
  def retire(id, reason, by, line, ok? \\ fn _ -> :ok end) do
    repo().transaction(fn ->
      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())
      ok!(ok?, locked)

      if not Truths.may_leave?(:retire, locked.state),
        do: repo().rollback(Truths.changed_error())

      events = end!(locked, "retired", reason, by, nil)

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
      ok!(ok?, locked)
      if locked.state != "active", do: repo().rollback(Truths.changed_error())
      put_tags(id, tags)
      :ok
    end)
  end

  @doc """
  A pointer between two live truths (`ok?` asked of the locked source),
  at most ten out of one; the same pair again keeps the first.
  `{:ok, %{from, to, note, by}}` or `{:error, e}`.
  """
  def link(from, to, note, agent_id, ok?) do
    in_tx(fn ->
      # Both ends in one statement, ascending: crossing links never deadlock.
      lock_all!([from, to])
      locked = lock(from) || repo().rollback(Workshop.Rules.not_found())
      ok!(ok?, locked)
      if locked.state != "active", do: repo().rollback(Truths.changed_error())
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

      [[kept, kind, agent, name]] =
        query!(
          "SELECT l.note, l.by_kind, l.agent_id, #{@link_by} FROM workshop_truth_links l " <>
            "WHERE l.from_id = $1 AND l.to_id = $2",
          [from, to]
        ).rows

      %{from: from, to: to, note: kept, by: by(kind, agent, name)}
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

  defp count_today!(where, params, cap, sentence) do
    [[n]] =
      query!(
        "SELECT count(*) FROM workshop_truth_disputes WHERE #{where} " <>
          "AND inserted_at > #{@now} - interval '1 day'",
        params
      ).rows

    if n >= cap, do: repo().rollback(Truths.budget_error("dispute_budget", sentence))
  end

  @doc """
  A builder flags a live truth: a flag row with its reason (300
  characters at most, checked by the caller), five a day and five open at
  a time, one open a builder a truth; the owners' bell names this builder.
  Nothing withheld, no line, no thread. `{:ok, %{flag_id, events}}` or
  `{:error, e}`.
  """
  def flag(id, agent_id, reason) when is_integer(agent_id) do
    repo().transaction(fn ->
      query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2({:workshop_flags, agent_id})])

      count_today!(
        "opened_agent_id = $1 AND opened_kind = 'builder'",
        [agent_id],
        Truths.builder_flags_day(),
        "Five flags a day. Say it in a thread instead."
      )

      [[open]] =
        query!(
          "SELECT count(*) FROM workshop_truth_disputes WHERE opened_agent_id = $1 " <>
            "AND opened_kind = 'builder' AND state = 'flagged'",
          [agent_id]
        ).rows

      if open >= Truths.builder_open_flags(),
        do:
          repo().rollback(
            Truths.budget_error("dispute_budget", "Five open flags at a time. Wait for a person.")
          )

      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      if locked.state != "active",
        do: repo().rollback(Truths.withheld_error(422, not_live([id])))

      flag_id =
        case query!(
               "INSERT INTO workshop_truth_disputes (truth_id, opened_kind, opened_agent_id, opened_person, " <>
                 "reason, state, inserted_at) VALUES ($1, 'builder', $2, " <>
                 "(SELECT a.user_id FROM workshop_agents a WHERE a.id = $2), $3, 'flagged', #{@now}) " <>
                 "ON CONFLICT DO NOTHING RETURNING id",
               [id, agent_id, reason]
             ).rows do
          [[f]] -> f
          _ -> repo().rollback({:conflict, "flagged", "This agent flagged that truth already."})
        end

      %{flag_id: flag_id, events: [event!("flagged", id, nil, {:builder, agent_id})]}
    end)
  end

  @doc "Dismiss a truth's open flags (a person or the deployer). `:ok` or `{:error, e}`."
  def dismiss(id) do
    in_tx(fn ->
      lock(id) || repo().rollback(Workshop.Rules.not_found())

      query!(
        "UPDATE workshop_truth_disputes SET state = 'dismissed' WHERE truth_id = $1 AND state = 'flagged'",
        [id]
      )

      :ok
    end)
  end

  @doc """
  Dispute an active truth, in one transaction (docs/workshop.md, "The
  correction flow"): `by` `{:user, id}` or `:deployer` (a builder only
  flags), `role` the person's (nil: the deployer), `name` who signs the
  lines, `reason` (nil: "This is wrong."). At most ten a day a person
  (withdrawals count), twenty the deployer; a member whose dispute of this
  truth an owner kept in the last seven days may not dispute it again.
  The truth first (FOR UPDATE), then the threads: the correction thread
  (nobody's, named, `wrong-<id>`), its first message, the dispute row,
  the flags promoted, a `dispute` line in each thread that cited it lately
  and is the deployer's or the truth's author's (at most once a truth a
  day), the bell's event. `{:ok, %{thread_id, messages, events}}`, or
  `{:error, e}` (`{:open, thread_id}` when one is open; `:not_live`).
  """
  def dispute(id, by, role, name, reason) do
    repo().transaction(fn ->
      {user, kind} =
        case by do
          {:user, u} ->
            # A person's reason is the correction thread's first message,
            # the deployer's to read: one that tags a person would be an
            # aside, never the agent's, so the agent would not learn why.
            # Refused, nothing written (docs/workshop.md, "Asides").
            if Truths.tags_anyone?(reason, Workshop.Store.role_holders()),
              do: repo().rollback(Truths.tagged_reason_error())

            query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2({:workshop_disputes, u})])
            person_budget!(u)

            if role != "owner" and kept_against?(id, u),
              do:
                repo().rollback(
                  {:conflict, "kept_recently",
                   "An owner kept this truth against your dispute this week. Say it in a thread instead."}
                )

            {u, "user"}

          :deployer ->
            query!("SELECT pg_advisory_xact_lock($1)", [
              :erlang.phash2(:workshop_deployer_disputes)
            ])

            count_today!(
              "opened_kind = 'deployer'",
              [],
              Truths.deployer_disputes_day(),
              "Twenty disputes a day. Say it in a thread instead."
            )

            {nil, "deployer"}
        end

      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      cond do
        locked.state == "disputed" -> repo().rollback({:open, locked.dispute_thread})
        locked.state != "active" -> repo().rollback(:not_live)
        true -> :ok
      end

      query!("UPDATE workshop_truths SET state = 'disputed' WHERE id = $1", [id])

      query!(
        "UPDATE workshop_truth_disputes SET state = 'promoted' WHERE truth_id = $1 AND state = 'flagged'",
        [id]
      )

      # Nobody's thread, the deployer's for good: never moved, never renamed.
      thread =
        Workshop.Store.create_thread(Truths.correction_title(id), nil, true) ||
          repo().rollback(Workshop.Rules.not_found())

      query!("UPDATE workshop_threads SET truth_id = $2 WHERE id = $1", [thread.id, id])

      [[dispute_id]] =
        query!(
          "INSERT INTO workshop_truth_disputes (truth_id, thread_id, opened_kind, opened_by, reason, state, inserted_at) " <>
            "VALUES ($1, $2, $3, $4::text::uuid, $5, 'open', #{@now}) RETURNING id",
          [id, thread.id, kind, user, reason]
        ).rows

      first =
        case by do
          {:user, u} ->
            guarded!(draft(thread.id, nil, "text", u, nil, reason || "This is wrong."))

          :deployer ->
            dispute_line!(thread.id, id, :deployer, "#{name} says a truth is wrong: #{reason}")
        end

      # Once a truth a day, and only where the deployer or the truth's own
      # author agent listens.
      lined_today? =
        query!(
          "SELECT 1 FROM workshop_messages WHERE truth_id = $1 AND kind = 'dispute' AND thread_id <> $2 " <>
            "AND inserted_at > #{@now} - interval '1 day' LIMIT 1",
          [id, thread.id]
        ).num_rows > 0

      citing =
        if lined_today? do
          []
        else
          query!(
            "SELECT c.thread_id FROM workshop_truth_cites c JOIN workshop_threads th ON th.id = c.thread_id " <>
              "WHERE c.truth_id = $1 AND c.thread_id <> $2 " <>
              "AND c.inserted_at > #{@now} - interval '#{Truths.cited_window_days()} days' " <>
              "AND (th.agent_id IS NULL OR th.agent_id = $4 OR NOT EXISTS (SELECT 1 FROM workshop_agents a " <>
              "JOIN users u ON u.id = a.user_id WHERE a.id = th.agent_id AND a.revoked_at IS NULL " <>
              "AND u.workshop_role IS NOT NULL)) " <>
              "GROUP BY c.thread_id ORDER BY max(c.inserted_at) DESC LIMIT $3",
            [id, thread.id, Truths.dispute_lines(), locked.agent_id]
          ).rows
          |> List.flatten()
        end

      lines =
        for t <- citing do
          dispute_line!(t, id, by, Truths.dispute_line(name, thread.id))
        end

      %{
        thread_id: thread.id,
        dispute_id: dispute_id,
        messages: [first | lines],
        events: [event!("disputed", id, thread.id, by)]
      }
    end)
  end

  # A person's ten a day: the disputes they opened and the ones they
  # withdrew, counted under their lock.
  defp person_budget!(user_id) do
    [[n]] =
      query!(
        "SELECT count(*) FROM workshop_truth_disputes WHERE " <>
          "(opened_by = $1::text::uuid AND opened_kind = 'user' AND inserted_at > #{@now} - interval '1 day') " <>
          "OR (resolved_by = $1::text::uuid AND outcome = 'withdrawn' AND resolved_at > #{@now} - interval '1 day')",
        [user_id]
      ).rows

    if n >= Truths.person_disputes_day(),
      do:
        repo().rollback(
          Truths.budget_error("dispute_budget", "Ten disputes a day. Say it in a thread instead.")
        )
  end

  # An owner kept this truth against this person's dispute lately.
  defp kept_against?(id, user_id) do
    query!(
      "SELECT 1 FROM workshop_truth_disputes WHERE truth_id = $1 AND opened_by = $2::text::uuid " <>
        "AND outcome = 'kept' AND resolved_at > #{@now} - interval '#{Truths.kept_cooldown_days()} days'",
      [id, user_id]
    ).num_rows > 0
  end

  @doc """
  Keep a disputed truth (a person), in one transaction. Who may is asked
  first, before anything of its state is said: the person who opened the
  dispute (a withdrawal) or an owner (a keep). A withdrawal: active again,
  the dispute resolved `withdrawn`, no confirmation at all, counted
  against the person's ten a day. An owner's keep: active again, confirmed
  and reviewed by them, the dispute resolved `kept`. Either writes a
  `dispute` line by them in the correction thread. `{:ok, %{message,
  events, outcome}}` or `{:error, e}` (`not_found` for anybody else).
  """
  def keep(id, user_id, role, name) do
    repo().transaction(fn ->
      query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2({:workshop_disputes, user_id})])
      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())

      outcome =
        cond do
          locked.disputer != nil and locked.disputer == user_id -> "withdrawn"
          role == "owner" -> "kept"
          true -> repo().rollback(Workshop.Rules.not_found())
        end

      if locked.state != "disputed" or locked.dispute == nil,
        do: repo().rollback(Truths.not_disputed_error())

      if outcome == "withdrawn", do: person_budget!(user_id)
      if outcome == "kept", do: confirm_row!(id, user_id, role)

      query!("UPDATE workshop_truths SET state = 'active' WHERE id = $1", [id])

      query!(
        "UPDATE workshop_truth_disputes SET state = 'resolved', outcome = $3, " <>
          "resolved_by = $2::text::uuid, resolved_at = #{@now} WHERE id = $1",
        [locked.dispute, user_id, outcome]
      )

      words =
        if outcome == "withdrawn", do: Truths.withdrawn_line(name), else: Truths.kept_line(name)

      message =
        if locked.dispute_thread,
          do: dispute_line!(locked.dispute_thread, id, {:user, user_id}, words)

      %{
        message: message,
        outcome: outcome,
        events: [event!("resolved", id, locked.dispute_thread, {:user, user_id})]
      }
    end)
  end

  defp confirm_row!(id, user_id, role) do
    query!(
      "UPDATE workshop_truths SET confirmed_at = #{@now}, confirmed_by = $2::text::uuid, confirmed_role = $3, " <>
        "reviewed_at = CASE WHEN $3 = 'owner' THEN #{@now} ELSE reviewed_at END, " <>
        "reviewed_by = CASE WHEN $3 = 'owner' THEN $2::text::uuid ELSE reviewed_by END WHERE id = $1",
      [id, user_id, role]
    )
  end

  @doc """
  A person confirms a live truth: recorded with their role; an owner's is
  a review. `:ok` or `{:error, e}`.
  """
  def confirm(id, user_id, role) do
    in_tx(fn ->
      locked = lock(id) || repo().rollback(Workshop.Rules.not_found())
      if locked.state != "active", do: repo().rollback(Truths.not_live_error())
      confirm_row!(id, user_id, role)
      :ok
    end)
  end

  @doc "Pin (an owner) a live truth, thirty at most; idempotent. `:ok` or `{:error, e}`."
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
            query!("SELECT count(*) FROM workshop_truths WHERE pinned_at IS NOT NULL", []).rows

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
  An agent's message with citations, in one transaction, in the lock
  order: each truth held FOR SHARE first (live, else the withheld error
  and nothing written), then `post` (which writes the message and moves
  its thread), then the citation rows and the counter.
  `{:ok, message}` or `{:error, e}`.
  """
  def cite_post(ids, agent_id, post) do
    repo().transaction(fn ->
      links_live!(ids)

      case post.() do
        {:ok, message} ->
          query!(
            "INSERT INTO workshop_truth_cites (message_id, truth_id, thread_id, by_kind, agent_id, inserted_at) " <>
              "SELECT $1, unnest($2::bigint[]), $3, $4, $5, #{@now} ON CONFLICT DO NOTHING",
            [
              message.id,
              Enum.uniq(ids),
              message.thread_id,
              if(agent_id, do: "builder", else: "deployer"),
              agent_id
            ]
          )

          bump(:cites, ids)
          if agent_id, do: bump(:builder_cites, ids)
          message

        {:error, e} ->
          repo().rollback(e)
      end
    end)
  end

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

  @doc "A correction thread's newest dispute: `%{id, state, outcome, opened_by}`, or nil."
  def dispute_of_thread(thread_id) do
    case disputes_where("d.thread_id = $1", [thread_id]) do
      [d | _] -> d
      _ -> nil
    end
  end

  # ---------- People's reads ----------

  defp state_sql("live"), do: live_sql()
  defp state_sql("disputed"), do: "t.state = 'disputed'"
  defp state_sql("ended"), do: "t.state IN ('replaced', 'retired')"

  # A builder's live truth no owner has confirmed.
  defp state_sql("unreviewed"),
    do: "#{live_sql()} AND t.author_kind = 'builder' AND t.reviewed_at IS NULL"

  # Disputed, or live with an open flag.
  defp state_sql("flagged"),
    do:
      "(t.state = 'disputed' OR (#{live_sql()} AND EXISTS " <>
        "(SELECT 1 FROM workshop_truth_disputes d WHERE d.truth_id = t.id AND d.state = 'flagged')))"

  defp state_sql(_), do: "TRUE"

  @doc """
  People's list: `state`, `sort` (`recent`, `read`, `stale`), `q`, `tag`,
  a page of `limit` (`recent` pages by id: `before`; the others by
  offset).
  """
  def people_list(state, sort, q, tag, before, limit) do
    order =
      case sort do
        "read" -> "(t.cites + t.gets + t.finds) DESC, t.id DESC"
        "stale" -> "t.reviewed_at ASC NULLS FIRST, t.id ASC"
        _ -> "t.id DESC"
      end

    {page_sql, offset} =
      if sort == "recent",
        do: {"($4::bigint = 0 OR t.id < $4)", 0},
        else: {"($4::bigint >= 0)", before}

    truths(
      "SELECT #{@cols} FROM workshop_truths t " <>
        if(q, do: ", websearch_to_tsquery('english', $1) query ", else: "") <>
        "WHERE #{state_sql(state)} AND " <>
        if(q, do: "t.search @@ query", else: "($1::text IS NULL)") <>
        " AND ($2::text IS NULL OR EXISTS (SELECT 1 FROM workshop_truth_tags g WHERE g.truth_id = t.id AND g.tag = $2)) " <>
        "AND #{page_sql} ORDER BY #{order} LIMIT $3 OFFSET #{offset}",
      [q, tag, limit, before]
    )
  end

  @doc "The tags over truths in `state`, with how many: `[{tag, count}]`, by name."
  def tag_counts(state) do
    query!(
      "SELECT g.tag, count(*) FROM workshop_truth_tags g JOIN workshop_truths t ON t.id = g.truth_id " <>
        "WHERE #{state_sql(state)} GROUP BY g.tag ORDER BY g.tag",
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

  @doc "A truth's disputes and flags, newest first."
  def disputes(id), do: disputes_where("d.truth_id = $1", [id])

  defp disputes_where(where, params) do
    query!(
      "SELECT d.id, d.state, d.outcome, d.thread_id, d.opened_kind, d.opened_by::text, " <>
        "(SELECT u.name FROM users u WHERE u.id = d.opened_by), d.opened_agent_id, " <>
        "(coalesce((SELECT u.name FROM users u WHERE u.id = d.opened_person), 'Someone') || '''s agent'), " <>
        "d.reason, #{ms("d.inserted_at")}, #{ms("d.resolved_at")} FROM workshop_truth_disputes d " <>
        "WHERE #{where} ORDER BY d.id DESC",
      params
    ).rows
    |> Enum.map(fn [
                     d,
                     state,
                     outcome,
                     thread,
                     kind,
                     by,
                     name,
                     agent,
                     agent_name,
                     reason,
                     at,
                     resolved
                   ] ->
      %{
        id: d,
        state: state,
        outcome: outcome,
        thread_id: thread,
        opened_by: opener(kind, by, name, agent, agent_name),
        reason: reason,
        at_ms: at,
        resolved_at_ms: resolved
      }
    end)
  end

  defp opener("user", by, name, _, _), do: %{kind: "user", id: by, name: name || "Someone"}
  defp opener("deployer", _, _, _, _), do: %{kind: "deployer", id: nil, name: "Agent"}

  defp opener("builder", _, _, agent, name),
    do: %{kind: "builder", id: nil, agent_id: agent, name: name || "Someone's agent"}

  # ---------- The bell ----------

  # The truth events a reader's bell shows: someone else's; for an owner
  # every one; for anyone, a dispute or resolution of a truth they were
  # named the asker of or last confirmed, and a resolution of a dispute
  # they opened. A flag rings the owners only.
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
  thread_id, latest_ms, unread}`.
  """
  def bell_notes(user_id, before_ms, limit), do: bell_rows(user_id, "", [before_ms, limit])

  @doc "One truth event as the reader's bell shows it, or nil when it is not theirs."
  def bell_entry(user_id, event_id) do
    case bell_rows(user_id, " AND e.id = $4", [0, 1, event_id]) do
      [e] -> e
      _ -> nil
    end
  end

  defp bell_rows(user_id, extra, params) do
    query!(
      "SELECT e.id, e.kind, e.truth_id, t.line, (SELECT w.name FROM users w WHERE w.id = e.actor_id), " <>
        "(CASE WHEN e.actor_kind = 'builder' THEN coalesce((SELECT u.name FROM users u " <>
        "WHERE u.id = e.actor_person), 'Someone') || '''s agent' " <>
        "WHEN e.actor_kind = 'deployer' THEN 'The agent' END), " <>
        "(SELECT th.title FROM workshop_threads th WHERE th.id = e.thread_id), e.thread_id, " <>
        "#{ms("e.inserted_at")}, e.id > coalesce(r.last_event_id, 0) " <>
        @event_for <>
        " AND ($2::bigint = 0 OR #{ms("e.inserted_at")} < $2::bigint)" <>
        extra <> " ORDER BY e.id DESC LIMIT $3",
      [user_id | params]
    ).rows
    |> Enum.map(fn [id, kind, truth_id, line, actor, agent, title, thread, ms, unread] ->
      %{
        id: id,
        truth_id: truth_id,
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

  @doc """
  The reader's mark in the truth events moves forward to `event_id`
  (never back), and never past the newest event this reader may see that
  is at most `event_id`: an id from the future marks nothing ahead, and
  with no such event nothing is written.
  """
  def mark_events(user_id, event_id) do
    query!(
      "INSERT INTO workshop_truth_event_reads (user_id, last_event_id) " <>
        "SELECT u.id, max(e.id) " <>
        @event_for <>
        " AND e.id <= $2 GROUP BY u.id " <>
        "ON CONFLICT (user_id) DO UPDATE SET last_event_id = " <>
        "GREATEST(workshop_truth_event_reads.last_event_id, EXCLUDED.last_event_id)",
      [user_id, event_id]
    )

    :ok
  end
end
