defmodule Workshop.Store do
  @moduledoc """
  The Workshop's rows (docs/workshop.md, "The rows"): threads, messages,
  images, read marks, the agent's status line, roles, releases, the
  budgets' usage and the broadcasts. IO only: who may see what, what a
  message may hold and what goes on the wire are `Workshop.Rules`,
  `Workshop.Wire` and the handlers'.

  Every read is SQL with `::text` on the uuids, so ids leave as strings.
  Names and roles are read from the host's `users` table (`id`, `name`,
  `workshop_role`; docs/host.md). Message bodies are never logged.
  """

  alias Workshop.Config

  @inbox_topic "workshop_inbox"

  defp repo, do: Config.repo()
  defp query!(sql, params), do: repo().query!(sql, params)

  # ---------- Roles and names (the host's `users`) ----------

  @doc "The account's role, \"owner\" or \"member\", or nil (`users.workshop_role`)."
  def role(user_id) when is_binary(user_id) do
    case Ecto.UUID.cast(user_id) do
      {:ok, uuid} ->
        case query!("SELECT workshop_role FROM users WHERE id = $1::text::uuid", [uuid]).rows do
          [[role]] -> role
          _ -> nil
        end

      :error ->
        nil
    end
  end

  def role(_), do: nil

  @doc "How many accounts other than `user_id` hold the owner role."
  def owners_other_than(user_id) when is_binary(user_id) do
    [[n]] =
      query!(
        "SELECT count(*) FROM users WHERE workshop_role = 'owner' AND id <> $1::text::uuid",
        [user_id]
      ).rows

    n
  end

  @doc "The account a username names (any case): `{id, name, role}`, or nil."
  def find_user(username) do
    case query!(
           "SELECT id::text, name, workshop_role FROM users WHERE lower(name) = lower($1)",
           [username]
         ).rows do
      [[id, name, role]] -> {id, name, role}
      _ -> nil
    end
  end

  @doc "Give the account a role, or take it away (`nil`)."
  def set_role(user_id, role) when role in [nil, "owner", "member"] do
    {:ok, :ok} =
      repo().transaction(fn ->
        query!("UPDATE users SET workshop_role = $2 WHERE id = $1::text::uuid", [user_id, role])

        # Telegram is an owner's alone: a role taken, or made a member's,
        # takes the bot's token and chat with it (docs/workshop.md,
        # "Telegram"). Only where v9's table is there: a host on this
        # library whose database is not at v9 yet must still be able to
        # take a role away (the off-switch).
        if role != "owner" and telegram_table?(),
          do: query!("DELETE FROM workshop_telegram WHERE user_id = $1::text::uuid", [user_id])

        :ok
      end)

    :ok
  rescue
    # A host that kept v1's one-owner index (docs/host.md, "Keeping one
    # owner"): a second owner is refused by it, said as a sentence.
    e in Postgrex.Error ->
      if one_owner_violation?(e), do: {:error, :one_owner_index}, else: reraise(e, __STACKTRACE__)
  end

  defp telegram_table? do
    query!("SELECT to_regclass('workshop_telegram') IS NOT NULL", []).rows == [[true]]
  end

  defp one_owner_violation?(%Postgrex.Error{postgres: %{code: :unique_violation} = pg}),
    do: Map.get(pg, :constraint) == "users_one_workshop_owner"

  defp one_owner_violation?(_), do: false

  @doc """
  Whether v1's one-owner index is still there (a host that kept it:
  docs/host.md, "Keeping one owner"), so a second owner would be refused.
  """
  def one_owner_index? do
    query!(
      "SELECT 1 FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid " <>
        "WHERE x.indrelid = to_regclass('users') AND i.relname = 'users_one_workshop_owner'",
      []
    ).rows != []
  end

  @doc "Every account holding a role, `[{id, name}]` (whom a message may tag)."
  def role_holders do
    query!(
      "SELECT id::text, name FROM users WHERE workshop_role IN ('owner', 'member') ORDER BY lower(name)",
      []
    ).rows
    |> Enum.map(fn [id, name] -> {id, name} end)
  end

  @doc "An account's name, or nil."
  def name(user_id) when is_binary(user_id) do
    case Ecto.UUID.cast(user_id) do
      {:ok, uuid} -> Map.get(names([uuid]), uuid)
      :error -> nil
    end
  end

  def name(_), do: nil

  defp names([]), do: %{}

  defp names(ids) do
    query!("SELECT id::text, name FROM users WHERE id = ANY($1::text[]::uuid[])", [Enum.uniq(ids)]).rows
    |> Map.new(fn [id, name] -> {id, name} end)
  end

  # ---------- Threads ----------

  # A thread as people read it, and as the agent does: the agent's
  # `last_message_ms` and `last_message_id` are of the messages it may read
  # (no aside), from the lateral `seen` the agent's reads join
  # (`@agent_seen`), so an aside moves nothing the agent sees.
  defp thread_cols(:people) do
    """
    t.id, t.title, t.archived_at IS NOT NULL,
    (extract(epoch from t.last_message_at) * 1000)::bigint,
    coalesce((SELECT max(m.id) FROM workshop_messages m WHERE m.thread_id = t.id), 0),
    t.status_state, t.status_text,
    (extract(epoch from t.status_at) * 1000)::bigint,
    (extract(epoch from t.inserted_at) * 1000)::bigint,
    t.created_by::text,
    #{owner_cols()},
    #{status_agent_cols()},
    #{starter_cols()}
    """
  end

  defp thread_cols(:agent) do
    """
    t.id, t.title, t.archived_at IS NOT NULL,
    (extract(epoch from #{activity(:agent)}) * 1000)::bigint,
    coalesce(seen.id, 0),
    t.status_state, t.status_text,
    (extract(epoch from t.status_at) * 1000)::bigint,
    (extract(epoch from t.inserted_at) * 1000)::bigint,
    t.created_by::text,
    #{owner_cols()},
    #{status_agent_cols()},
    #{starter_cols()}
    """
  end

  # Whether agent `a` is active: not revoked, and the person it works for
  # holds a Workshop role now (an account gone, or its role taken, and its
  # agent is nobody's).
  @active_agent "a.revoked_at IS NULL AND EXISTS " <>
                  "(SELECT 1 FROM users u WHERE u.id = a.user_id AND u.workshop_role IS NOT NULL)"

  # What agent `a` is called: it has no name of its own, only the person
  # it works for, as their username is now ("Bo's agent"), so it follows a
  # rename and cannot pass for the deployer or for anyone else.
  @agent_name "(coalesce((SELECT u.name FROM users u WHERE u.id = a.user_id), 'Someone') || '''s agent')"

  @doc "How a builder is called, from its person's username now: `\"<username>'s agent\"`."
  def builder_name(username) when is_binary(username), do: username <> "'s agent"

  # Agent $n still active and still owning thread `t` (a write's guard,
  # in the write's own statement).
  defp owns_sql(n),
    do:
      "EXISTS (SELECT 1 FROM workshop_agents a WHERE a.id = $#{n} AND a.id = t.agent_id AND #{@active_agent})"

  # The agent a thread belongs to now: its `agent_id` while that agent is
  # active, else nobody, which is the deployer. Read so on every query,
  # never written back, so a revoked agent's threads are the deployer's at
  # once.
  defp owner_cols do
    """
    (SELECT a.id FROM workshop_agents a WHERE a.id = t.agent_id AND #{@active_agent}),
    (SELECT #{@agent_name} FROM workshop_agents a WHERE a.id = t.agent_id AND #{@active_agent})
    """
  end

  # The owner's last check-in, and the thread's starter's active builder
  # (whom a move to "mine" names) and its last check-in.
  defp starter_cols do
    """
    (SELECT (extract(epoch from p.seen_at) * 1000)::bigint FROM workshop_presence p
      WHERE p.key = 'builder:' || t.agent_id::text),
    (SELECT a.id FROM workshop_agents a WHERE a.user_id = t.created_by AND #{@active_agent}),
    (SELECT #{@agent_name} FROM workshop_agents a WHERE a.user_id = t.created_by AND #{@active_agent}),
    (SELECT (extract(epoch from p.seen_at) * 1000)::bigint FROM workshop_agents a
       JOIN workshop_presence p ON p.key = 'builder:' || a.id::text
      WHERE a.user_id = t.created_by AND #{@active_agent})
    """
  end

  # The builder that set the thread's status line, as messages name their
  # writer (null: the deployer, or no status).
  defp status_agent_cols do
    """
    t.status_agent_id,
    (SELECT #{@agent_name} FROM workshop_agents a WHERE a.id = t.status_agent_id)
    """
  end

  # The messages the agent may read in a thread: every one but an aside. A
  # thread whose messages are all asides is not there for it (one with no
  # message at all, a moment before its first lands, is).
  @agent_seen """
  JOIN LATERAL (
    SELECT max(m.id) AS id, max(m.inserted_at) AS at FROM workshop_messages m
     WHERE m.thread_id = t.id AND NOT m.aside
  ) seen ON (seen.id IS NOT NULL
             OR NOT EXISTS (SELECT 1 FROM workshop_messages a WHERE a.thread_id = t.id))
  """

  defp view(nil), do: :agent
  defp view(_reader), do: :people

  # Where a list orders by: the thread's activity, for the agent only what
  # it may read.
  defp activity(:people), do: "t.last_message_at"
  defp activity(:agent), do: "coalesce(seen.at, t.last_message_at)"

  # What a list row carries besides the thread: the reader's unread count
  # (texts and cards by others after the reader's mark; 0 with no reader,
  # the agent), whether a card in it waits for the owner, its place in the
  # order (its activity in microseconds: the page's cursor) and its
  # newest message as a preview (a text, a card or an answer; for the agent
  # never an aside).
  defp listed_cols(view) do
    unread =
      case view do
        :people ->
          """
          (SELECT count(*) FROM workshop_messages m
            WHERE m.thread_id = t.id AND m.kind IN ('text', 'approval')
              AND m.user_id IS DISTINCT FROM $1::text::uuid
              AND m.id > coalesce((SELECT r.last_read_message_id FROM workshop_reads r
                                    WHERE r.user_id = $1::text::uuid AND r.thread_id = t.id), 0))
          """

        :agent ->
          "0"
      end

    """
    #{thread_cols(view)}, #{unread},
    EXISTS (SELECT 1 FROM workshop_messages p WHERE p.thread_id = t.id AND p.approval_state = 'pending'),
    (extract(epoch from #{activity(view)}) * 1000000)::bigint,
    last.author_kind, last.user_id, last.text, last.images, last.card_state, last.agent_name,
    #{pinned_col(view)},
    #{facts_cols(view)}
    """
  end

  # A row's facts, for people's list only (the agent's is NULLs): how many
  # texts and cards the thread holds (a person sees them all, asides
  # included; never a status line, an answer or a reaction), how many
  # releases name it, and the people who have written a text in it, in
  # the order they first did. One aggregate each over the thread's own
  # rows (`workshop_messages (thread_id, id)`), so a page of 30 is 30
  # index ranges, never a query per row; the releases are one row per
  # deploy.
  defp facts_cols(:people) do
    """
    (SELECT count(*) FROM workshop_messages c WHERE c.thread_id = t.id AND c.kind IN ('text', 'approval')),
    (SELECT count(*) FROM workshop_releases r WHERE t.id = ANY(r.thread_ids)),
    (SELECT array_agg(w.user_id ORDER BY w.first)
       FROM (SELECT c.user_id::text AS user_id, min(c.id) AS first FROM workshop_messages c
              WHERE c.thread_id = t.id AND c.author_kind = 'user' AND c.kind = 'text'
              GROUP BY c.user_id) w)
    """
  end

  defp facts_cols(:agent), do: "NULL::bigint, NULL::bigint, NULL::text[]"

  # Whether the reader pinned the thread for themselves (docs/workshop.md,
  # "Pins"): people's list only; the agent's is NULL (it has no pins and
  # sees nobody's).
  @pinned "EXISTS (SELECT 1 FROM workshop_pins pn WHERE pn.user_id = $1::text::uuid AND pn.thread_id = t.id)"

  defp pinned_col(:people), do: @pinned
  defp pinned_col(:agent), do: "NULL::boolean"

  # People's order leads with the reader's pins: (pinned, activity, id),
  # newest first; the agent's is (activity, id), as ever.
  defp pin_key(:people), do: "(CASE WHEN #{@pinned} THEN 1 ELSE 0 END)"

  # `no_cards`: a builder's list, whose previews never show a card's state
  # nor an owner's answer (`Workshop.Handlers.Agent`, a builder reads no
  # approval facts).
  defp listed_from(view, opts) do
    kinds =
      if opts[:no_cards], do: "('text', 'approval')", else: "('text', 'approval', 'answer')"

    """
    FROM workshop_threads t
    #{if view == :agent, do: @agent_seen, else: ""}
    LEFT JOIN LATERAL (
      SELECT m.author_kind, m.user_id::text AS user_id,
             (SELECT #{@agent_name} FROM workshop_agents a WHERE a.id = m.agent_id) AS agent_name,
             CASE WHEN m.kind = 'approval' THEN coalesce(m.approval_title, '') ELSE left(m.body, 200) END AS text,
             (SELECT count(*) FROM workshop_files f WHERE f.message_id = m.id) AS images,
             CASE WHEN m.kind = 'approval' THEN m.approval_state
                  WHEN m.kind = 'answer' THEN (SELECT c.approval_state FROM workshop_messages c WHERE c.id = m.answer_of)
             END AS card_state
        FROM workshop_messages m
       WHERE m.thread_id = t.id AND m.kind IN #{kinds}
             #{if view == :agent, do: "AND NOT m.aside", else: ""}
       ORDER BY m.id DESC LIMIT 1
    ) last ON true
    """
  end

  @doc """
  A page of the threads not archived (with `archived: true`, the archived
  ones only; with `archived: :all`, both together), newest activity first,
  older than the cursor `{last_message_us, id}` (nil: the newest), at most
  `limit`. Each is `%{thread, unread, pending, order_us, preview, pinned}`.
  For a reader, the threads they pinned come first (`pinned`), in the same
  order among themselves: the order is (pinned, activity, id) and the
  cursor `{pinned 0|1, last_message_us, id}` (a two-part cursor is read as
  past the pins). The agent's (`pinned` nil) is as it was.
  `reader` is the account counting unread; nil is the agent: 0 unread,
  and only what it may read (no thread whose only messages are asides; a
  preview, an order and a last message that are never an aside's).
  """
  def threads(reader, before, limit, opts \\ []) do
    view = view(reader)

    which =
      case opts[:archived] do
        :all -> "WHERE true"
        true -> "WHERE t.archived_at IS NOT NULL"
        _ -> "WHERE t.archived_at IS NULL"
      end

    params = if reader, do: [reader], else: []
    n = length(params)

    before =
      case {view, before} do
        {:people, {us, id}} -> {0, us, id}
        {:agent, {_p, us, id}} -> {us, id}
        _ -> before
      end

    {keyset, params} =
      case before do
        {us, id} ->
          {" AND (#{activity(view)}, t.id) < " <>
             "((to_timestamp($#{n + 1}::double precision / 1000000) AT TIME ZONE 'UTC'), $#{n + 2})",
           params ++ [us, id]}

        {p, us, id} ->
          {" AND (#{pin_key(view)}, #{activity(view)}, t.id) < " <>
             "($#{n + 1}::int, (to_timestamp($#{n + 2}::double precision / 1000000) AT TIME ZONE 'UTC'), $#{n + 3})",
           params ++ [p, us, id]}

        nil ->
          {"", params}
      end

    order =
      case view do
        :people -> "#{pin_key(view)} DESC, #{activity(view)} DESC, t.id DESC"
        :agent -> "#{activity(view)} DESC, t.id DESC"
      end

    query!(
      "SELECT #{listed_cols(view)} #{listed_from(view, opts)} #{which}" <>
        keyset <>
        " ORDER BY #{order} LIMIT $#{length(params) + 1}",
      params ++ [limit]
    ).rows
    |> listed_maps()
  end

  @doc """
  Every thread with a card waiting for an owner, archived or not, newest
  activity first (at most 50): every owner's list pins them.
  """
  def pending_threads(reader) do
    view = view(reader)
    params = if reader, do: [reader], else: []

    query!(
      "SELECT #{listed_cols(view)} #{listed_from(view, [])} WHERE t.id IN " <>
        "(SELECT p.thread_id FROM workshop_messages p WHERE p.approval_state = 'pending') " <>
        "ORDER BY #{activity(view)} DESC, t.id DESC LIMIT 50",
      params
    ).rows
    |> listed_maps()
  end

  defp listed_maps(rows) do
    split = Enum.map(rows, &Enum.split(&1, 18))

    named =
      names(
        Enum.uniq(
          for({_, [_, _, _, "user", user_id | _]} <- split, user_id != nil, do: user_id) ++
            Enum.flat_map(split, fn {_, row} -> List.last(row) || [] end)
        )
      )

    Enum.map(split, fn {cols,
                        [
                          count,
                          pending,
                          order_us,
                          author_kind,
                          user_id,
                          text,
                          images,
                          card,
                          agent_name,
                          pinned,
                          messages,
                          releases,
                          people
                        ]} ->
      preview =
        if author_kind do
          %{
            agent: author_kind == "agent",
            user_id: user_id,
            name:
              if(author_kind == "agent",
                do: agent_name || agent_label(),
                else: name_or_someone(named, user_id)
              ),
            text: text || "",
            images: images,
            card_state: card
          }
        end

      facts =
        if messages do
          %{
            messages: messages,
            releases: releases,
            participants:
              Enum.map(people || [], &%{user_id: &1, name: name_or_someone(named, &1)})
          }
        end

      %{
        thread: thread_map(cols),
        unread: count,
        pending: pending,
        order_us: order_us,
        preview: preview,
        facts: facts,
        pinned: pinned
      }
    end)
  end

  defp name_or_someone(named, id) do
    case Map.get(named, id) do
      name when is_binary(name) -> name
      _ -> "Someone"
    end
  end

  def thread(id) when is_integer(id) do
    case query!("SELECT #{thread_cols(:people)} FROM workshop_threads t WHERE t.id = $1", [id]).rows do
      [row] -> thread_map(row)
      _ -> nil
    end
  end

  @doc """
  A thread as the agent reads it: nil while it holds nothing but asides;
  its last message (id and time) the newest the agent may read.
  """
  def agent_thread(id) when is_integer(id) do
    case query!(
           "SELECT #{thread_cols(:agent)} FROM workshop_threads t #{@agent_seen} WHERE t.id = $1",
           [id]
         ).rows do
      [row] -> thread_map(row)
      _ -> nil
    end
  end

  defp thread_map([
         id,
         title,
         archived,
         last_ms,
         last_id,
         state,
         text,
         status_ms,
         inserted_ms,
         by,
         agent_id,
         agent_name,
         status_agent_id,
         status_agent_name,
         agent_seen_ms,
         starter_agent_id,
         starter_agent_name,
         starter_seen_ms
       ]) do
    status =
      if state,
        do: %{
          state: state,
          text: text || "",
          at_ms: status_ms || 0,
          agent: status_agent_id && %{id: status_agent_id, name: status_agent_name}
        }

    %{
      id: id,
      title: title,
      archived: archived,
      last_message_ms: last_ms,
      last_message_id: last_id,
      status: status,
      inserted_ms: inserted_ms,
      created_by: by,
      agent: agent_id && %{id: agent_id, name: agent_name, seen_ms: agent_seen_ms},
      starter_agent:
        starter_agent_id &&
          %{id: starter_agent_id, name: starter_agent_name, seen_ms: starter_seen_ms}
    }
  end

  @doc "How an agent's words are signed when no minted agent wrote them: the deployer."
  def agent_label, do: "Agent"

  @doc """
  Make a thread: its title, who made it (nil: an agent), whether a person
  named it (a title they typed; v4's `named`) and the agent that owns it
  (nil: the deployer; v5).
  """
  def create_thread(title, created_by, named? \\ false, agent_id \\ nil) do
    # An owning builder must still be active as the row is written (else
    # nothing is written, and the answer is nil).
    case query!(
           "INSERT INTO workshop_threads (title, created_by, named, agent_id, last_message_at, inserted_at) " <>
             "SELECT $1, $2::text::uuid, $3, $4, (now() AT TIME ZONE 'UTC'), (now() AT TIME ZONE 'UTC') " <>
             "WHERE $4::bigint IS NULL OR EXISTS " <>
             "(SELECT 1 FROM workshop_agents a WHERE a.id = $4 AND #{@active_agent}) RETURNING id",
           [title, created_by, named?, agent_id]
         ).rows do
      [[id]] -> thread(id)
      _ -> nil
    end
  end

  @doc "A person's rename: the title, and the thread is named by a person from now on."
  def rename_thread(id, title) do
    case query!(
           "UPDATE workshop_threads SET title = $2, named = true WHERE id = $1",
           [id, title]
         ) do
      %{num_rows: 1} -> :ok
      _ -> :fixed
    end
  end

  @doc """
  The agent's rename: only while no person has named the thread (the
  write is `WHERE NOT named`, so a person's rename that lands first wins),
  and for a builder (`agent_id`) only while it is active and owns the
  thread, in the same statement. `:ok`, `:named` when a person has, or
  `:gone` when the builder no longer may.
  """
  def agent_rename_thread(id, title, agent_id \\ nil) do
    case query!(
           "UPDATE workshop_threads t SET title = $2 WHERE t.id = $1 AND NOT t.named " <>
             "AND ($3::bigint IS NULL OR #{owns_sql(3)})",
           [id, title, agent_id]
         ) do
      %{num_rows: 1} ->
        :ok

      _ ->
        if agent_id && not owns?(id, agent_id), do: :gone, else: :named
    end
  end

  @doc "Whether builder `agent_id` is active and owns thread `id`, now."
  def owns?(id, agent_id) do
    query!("SELECT 1 FROM workshop_threads t WHERE t.id = $1 AND #{owns_sql(2)}", [id, agent_id]).num_rows ==
      1
  end

  @doc "A person's pin on a thread, on (`true`) or off; idempotent. `:ok`."
  def set_pin(user_id, thread_id, true) do
    query!(
      "INSERT INTO workshop_pins (user_id, thread_id, pinned_at) " <>
        "VALUES ($1::text::uuid, $2, (now() AT TIME ZONE 'UTC')) ON CONFLICT DO NOTHING",
      [user_id, thread_id]
    )

    :ok
  end

  def set_pin(user_id, thread_id, false) do
    query!("DELETE FROM workshop_pins WHERE user_id = $1::text::uuid AND thread_id = $2", [
      user_id,
      thread_id
    ])

    :ok
  end

  @doc "Whether the person pinned the thread."
  def pinned?(user_id, thread_id) do
    query!(
      "SELECT 1 FROM workshop_pins WHERE user_id = $1::text::uuid AND thread_id = $2",
      [user_id, thread_id]
    ).num_rows > 0
  end

  def archive_thread(id) do
    query!(
      "UPDATE workshop_threads SET archived_at = coalesce(archived_at, (now() AT TIME ZONE 'UTC')) WHERE id = $1",
      [id]
    )

    :ok
  end

  def unarchive_thread(id) do
    query!("UPDATE workshop_threads SET archived_at = NULL WHERE id = $1", [id])
    :ok
  end

  @doc """
  Replace the thread's status (nil clears it), saying which builder set it
  (`agent_id`; nil: the deployer). A builder's write lands only while it is
  active and owns the thread, in the same statement: `:ok`, or `:gone`.
  """
  def set_status(id, status, agent_id \\ nil)

  def set_status(id, nil, agent_id) do
    guarded(
      "UPDATE workshop_threads t SET status_state = NULL, status_text = NULL, status_at = NULL, " <>
        "status_agent_id = NULL WHERE t.id = $1 AND ($2::bigint IS NULL OR #{owns_sql(2)})",
      [id, agent_id]
    )
  end

  def set_status(id, %{state: state, text: text, at_ms: at_ms}, agent_id) do
    guarded(
      "UPDATE workshop_threads t SET status_state = $2, status_text = $3, " <>
        "status_at = (to_timestamp($4::double precision / 1000) AT TIME ZONE 'UTC'), " <>
        "status_agent_id = $5 WHERE t.id = $1 AND ($5::bigint IS NULL OR #{owns_sql(5)})",
      [id, state, text, at_ms, agent_id]
    )
  end

  defp guarded(sql, params) do
    case query!(sql, params) do
      %{num_rows: 1} -> :ok
      _ -> :gone
    end
  end

  # ---------- Messages ----------

  @message_cols """
  m.id, m.thread_id, m.author_kind, m.user_id::text, m.author_role,
  m.kind, m.body, m.replies, m.approval_title, m.approval_ref, m.approval_state,
  (extract(epoch from m.answered_at) * 1000)::bigint, m.answer_of,
  (extract(epoch from m.inserted_at) * 1000)::bigint, m.answered_by::text, m.answered_role,
  (extract(epoch from m.spent_at) * 1000)::bigint,
  (extract(epoch from m.withdrawn_at) * 1000)::bigint,
  (SELECT r.version FROM workshop_releases r
    WHERE m.approval_state = 'approved' AND m.approval_ref LIKE 'deploy-%'
      AND r.sha = substr(m.approval_ref, 8)
    ORDER BY r.number LIMIT 1),
  m.aside, m.agent_id, (SELECT #{@agent_name} FROM workshop_agents a WHERE a.id = m.agent_id),
  m.handover_ref
  """

  @doc """
  A thread's messages before `before` (0: the newest), at most `limit`,
  oldest first. With `agent: true`, only what the agent may read: never an
  aside (a page is still `limit` of the others).
  """
  def messages(thread_id, before, limit, opts \\ []) do
    hide =
      if(opts[:agent], do: " AND NOT m.aside", else: "") <>
        if opts[:no_answers], do: " AND m.kind <> 'answer'", else: ""

    rows =
      if before > 0 do
        query!(
          "SELECT #{@message_cols} FROM workshop_messages m WHERE m.thread_id = $1 AND m.id < $2#{hide} " <>
            "ORDER BY m.id DESC LIMIT $3",
          [thread_id, before, limit]
        ).rows
      else
        query!(
          "SELECT #{@message_cols} FROM workshop_messages m WHERE m.thread_id = $1#{hide} " <>
            "ORDER BY m.id DESC LIMIT $2",
          [thread_id, limit]
        ).rows
      end

    rows |> Enum.reverse() |> hydrate()
  end

  def message(id) when is_integer(id) do
    case query!("SELECT #{@message_cols} FROM workshop_messages m WHERE m.id = $1", [id]).rows do
      [row] -> [row] |> hydrate() |> hd()
      _ -> nil
    end
  end

  # Whose inbox person's message `m` is for: the agent it was routed to
  # when it was written (v6), while that agent is still active, else the
  # deployer (null); a message from before v6 is the thread's owner's now.
  @heard_by "(CASE WHEN m.routed THEN " <>
              "(SELECT a.id FROM workshop_agents a WHERE a.id = m.routed_agent_id AND #{@active_agent}) " <>
              "ELSE (SELECT a.id FROM workshop_threads t JOIN workshop_agents a ON a.id = t.agent_id " <>
              "WHERE t.id = m.thread_id AND #{@active_agent}) END)"

  @doc """
  An agent's inbox: the lines after the cursor that are its, oldest first,
  never an aside. An aside's id (and any line that is another agent's) is
  simply passed over: the next line after it is found by the same
  `id > cursor`, so the cursor never waits on one.

  `nil` is the deployer: people's texts that were for it when they were
  written (the thread had no active builder then, or its builder is no
  longer active), every owner's answer to a card (cards are the deployer's
  alone), every builder's handover and every move of a thread to it. An
  agent id is that builder: people's texts that were for it, and every
  move of a thread to it, nothing else. Either hears the `dispute` lines
  (v9) in the threads it owns, never its own. A message is for the agent that
  owned its thread when it was written: a line written just before a move
  stays with whoever had the thread.
  """
  def inbox(cursor, limit, agent_id \\ nil)

  def inbox(cursor, limit, nil) do
    query!(
      "SELECT #{@message_cols} FROM workshop_messages m WHERE m.id > $1 AND (" <>
        "(m.author_kind = 'user' AND NOT m.aside AND m.kind = 'text' AND #{@heard_by} IS NULL) " <>
        "OR (m.author_kind = 'user' AND NOT m.aside AND m.kind = 'answer') " <>
        "OR m.kind = 'handover' OR (m.kind = 'move' AND m.move_agent_id IS NULL) " <>
        "OR (m.kind = 'dispute' AND #{@heard_by} IS NULL " <>
        "AND NOT (m.author_kind = 'agent' AND m.agent_id IS NULL))" <>
        ") ORDER BY m.id LIMIT $2",
      [cursor, limit]
    ).rows
    |> hydrate()
  end

  def inbox(cursor, limit, agent_id) when is_integer(agent_id) do
    query!(
      "SELECT #{@message_cols} FROM workshop_messages m WHERE m.id > $1 AND (" <>
        "(m.author_kind = 'user' AND NOT m.aside AND m.kind = 'text' AND #{@heard_by} = $3) " <>
        "OR (m.kind = 'move' AND m.move_agent_id = $3 AND EXISTS " <>
        "(SELECT 1 FROM workshop_agents a WHERE a.id = $3 AND #{@active_agent})) " <>
        "OR (m.kind = 'dispute' AND #{@heard_by} = $3 AND m.agent_id IS DISTINCT FROM $3)" <>
        ") ORDER BY m.id LIMIT $2",
      [cursor, limit, agent_id]
    ).rows
    |> hydrate()
  end

  @doc """
  The approved cards whose ref is `deploy-<sha>` (a ref is one card's, so
  at most one), read as `message/1` reads them: the cards a release of
  that commit makes live.
  """
  def deploy_cards(sha) do
    query!(
      "SELECT #{@message_cols} FROM workshop_messages m WHERE m.kind = 'approval' " <>
        "AND m.approval_state = 'approved' AND m.approval_ref = $1",
      ["deploy-" <> sha]
    ).rows
    |> hydrate()
  end

  @doc "The newest message id the agent may read (0 for none): an aside's is never it."
  def latest_id do
    [[id]] = query!("SELECT coalesce(max(id), 0) FROM workshop_messages WHERE NOT aside", []).rows
    id
  end

  # Rows to maps, each with its images (no bytes), its names and, for an
  # answer, the card it answers.
  defp hydrate([]), do: []

  defp hydrate(rows) do
    raw = Enum.map(rows, &message_raw/1)
    ids = Enum.map(raw, & &1.id)

    images =
      query!(
        "SELECT message_id, id, content_type, size, width, height FROM workshop_files " <>
          "WHERE message_id = ANY($1) ORDER BY id",
        [ids]
      ).rows
      |> Enum.group_by(&hd/1, fn [_, id, type, size, w, h] ->
        %{id: id, content_type: type, size: size, width: w, height: h}
      end)

    cards =
      case raw |> Enum.map(& &1.answer_of_id) |> Enum.reject(&is_nil/1) do
        [] ->
          []

        card_ids ->
          query!("SELECT #{@message_cols} FROM workshop_messages m WHERE m.id = ANY($1)", [
            card_ids
          ]).rows
          |> Enum.map(&message_raw/1)
      end

    named = names(Enum.flat_map(raw ++ cards, &people/1))

    cards =
      Map.new(cards, fn c ->
        {c.id, c |> named(named) |> Map.merge(%{images: [], tags: [], reactions: []})}
      end)

    tags = tags_of(ids)
    reactions = reactions_of(ids)
    referenced = Map.new(raw, fn m -> {m.id, refs_in(m)} end)
    titles = referenced |> Map.values() |> List.flatten() |> Enum.uniq() |> thread_titles()
    forms = Workshop.Forms.of_messages(ids)
    grids = Workshop.Grids.of_messages(ids)
    asked = Map.new(forms, &{&1.message_id, &1})
    answered = for f <- forms, f.answer_message_id, into: %{}, do: {f.answer_message_id, f}
    linked = Map.new(raw, fn m -> {m.id, links_in(m)} end)

    linked_titles =
      linked |> Map.values() |> List.flatten() |> Enum.uniq() |> Workshop.Docs.Links.resolve()

    Enum.map(raw, fn m ->
      m
      |> named(named)
      |> Map.put(:images, Map.get(images, m.id, []))
      |> Map.put(:answer_of, m.answer_of_id && Map.get(cards, m.answer_of_id))
      |> Map.put(:tags, Map.get(tags, m.id, []))
      |> Map.put(:reactions, Map.get(reactions, m.id, []))
      |> Map.put(:refs, refs_of(Map.fetch!(referenced, m.id), titles))
      |> Map.put(:links, Workshop.Docs.Links.of(Map.fetch!(linked, m.id), linked_titles))
      |> Map.put(:form, Map.get(asked, m.id))
      |> Map.put(:grid, Map.get(grids, m.id))
      |> Map.put(:answers_form, Map.get(answered, m.id))
    end)
  end

  # The docs, views and queries a text references (`Workshop.Rules.links/1`).
  defp links_in(%{kind: "text", body: body}) when is_binary(body), do: Workshop.Rules.links(body)
  defp links_in(_), do: []

  # The threads a text references (`Workshop.Rules.refs/1`), each titled
  # as it is now; one that does not exist is left out (its words stay
  # plain).
  defp refs_in(%{kind: "text", body: body}) when is_binary(body), do: Workshop.Rules.refs(body)
  defp refs_in(_), do: []

  defp refs_of(ids, titles) do
    for id <- ids, title = Map.get(titles, id), title != nil, do: %{id: id, title: title}
  end

  # Whom each message tags, with their names as they are now (a rename
  # shows; the written words stay as they were written).
  defp tags_of(ids) do
    query!(
      "SELECT g.message_id, g.user_id::text, u.name, g.written FROM workshop_tags g " <>
        "JOIN users u ON u.id = g.user_id WHERE g.message_id = ANY($1) ORDER BY g.message_id, u.name",
      [ids]
    ).rows
    |> Enum.group_by(&hd/1, fn [_, id, name, written] ->
      %{user_id: id, name: name, written: written}
    end)
  end

  # Each message's reactions, oldest first: `%{reaction, user_id, name}`.
  defp reactions_of(ids) do
    query!(
      "SELECT r.message_id, r.reaction, r.user_id::text, u.name FROM workshop_reactions r " <>
        "JOIN users u ON u.id = r.user_id WHERE r.message_id = ANY($1) " <>
        "ORDER BY r.message_id, r.inserted_at, u.name",
      [ids]
    ).rows
    |> Enum.group_by(&hd/1, fn [_, reaction, id, name] ->
      %{reaction: reaction, user_id: id, name: name}
    end)
  end

  defp people(m), do: Enum.reject([m.user_id, m.answered_by_id], &is_nil/1)

  defp named(m, named) do
    author =
      if m.author_kind == "user",
        do: %{user_id: m.user_id, name: name_or_someone(named, m.user_id), role: m.author_role},
        else: :agent

    card =
      m.card &&
        Map.put(m.card, :answered_by_name, m.answered_by_id && Map.get(named, m.answered_by_id))

    m
    |> Map.put(:author, author)
    |> Map.put(:card, card)
    |> Map.drop([:author_kind, :user_id, :author_role, :answered_by_id])
  end

  defp message_raw([
         id,
         thread_id,
         author_kind,
         user_id,
         author_role,
         kind,
         body,
         replies,
         card_title,
         card_ref,
         card_state,
         answered_ms,
         answer_of,
         inserted_ms,
         answered_by_id,
         answered_role,
         spent_ms,
         withdrawn_ms,
         live_in,
         aside,
         agent_id,
         agent_name,
         handover_ref
       ]) do
    %{
      id: id,
      thread_id: thread_id,
      author_kind: author_kind,
      user_id: user_id,
      author_role: author_role,
      answered_by_id: answered_by_id,
      kind: kind,
      body: body,
      replies: replies || [],
      card:
        card_state &&
          %{
            title: card_title,
            ref: card_ref,
            state: card_state,
            answered_ms: answered_ms,
            answered_by_id: answered_by_id,
            answered_role: answered_role,
            spent_ms: spent_ms,
            withdrawn_ms: withdrawn_ms,
            live_in: live_in
          },
      answer_of_id: answer_of,
      inserted_ms: inserted_ms,
      aside: aside == true,
      agent: agent_id && %{id: agent_id, name: agent_name},
      handover_ref: handover_ref
    }
  end

  @doc """
  Write a message and its images in one transaction and move the thread's
  `last_message_at`; answers the message as read back. `draft` is a map:
  thread_id, user_id (nil: an agent), kind, body, replies, card
  (`{title, ref}` or nil), answer_of, uploads (`%{content_type, width,
  height, bytes}`), and optionally tags, `agent_id` (the minted agent that
  writes it; nil: the deployer), `handover_ref` and `truth_id` (v9: the
  truth a `truth` or `dispute` line names).
  """
  def post(draft) do
    repo().transaction(fn ->
      {title, ref, state} =
        case draft.card do
          {title, ref} -> {title, ref, "pending"}
          nil -> {nil, nil, nil}
        end

      tags = Map.get(draft, :tags, [])

      [[id]] =
        query!(
          # A person's message is for the thread's owner as it is now.
          "INSERT INTO workshop_messages (thread_id, author_kind, user_id, author_role, kind, body, replies, " <>
            "approval_title, approval_ref, approval_state, answer_of, aside, agent_id, handover_ref, " <>
            "routed, routed_agent_id, move_agent_id, truth_id, inserted_at) " <>
            "VALUES ($1, $2, $3::text::uuid, (SELECT workshop_role FROM users WHERE id = $3::text::uuid), " <>
            "$4, $5, $6, $7, $8, $9, $10, $11, $12, $13, " <>
            "$3::text IS NOT NULL, CASE WHEN $3::text IS NOT NULL THEN " <>
            "(SELECT a.id FROM workshop_threads t JOIN workshop_agents a ON a.id = t.agent_id " <>
            "WHERE t.id = $1 AND #{@active_agent}) END, $14, $15, (now() AT TIME ZONE 'UTC')) RETURNING id",
          [
            draft.thread_id,
            if(draft.user_id, do: "user", else: "agent"),
            draft.user_id,
            draft.kind,
            draft.body,
            draft.replies,
            title,
            ref,
            state,
            draft.answer_of,
            tags != [],
            Map.get(draft, :agent_id),
            Map.get(draft, :handover_ref),
            Map.get(draft, :move_agent_id),
            Map.get(draft, :truth_id)
          ]
        ).rows

      for {user_id, written} <- tags do
        query!(
          "INSERT INTO workshop_tags (message_id, user_id, written) VALUES ($1, $2::text::uuid, $3) " <>
            "ON CONFLICT DO NOTHING",
          [id, user_id, written]
        )
      end

      # Each file's id, in the order the uploads were sent (a grid's
      # cells name them by that position).
      file_ids =
        for upload <- draft.uploads do
          [[file_id]] =
            query!(
              "INSERT INTO workshop_files (message_id, content_type, size, width, height, bytes, inserted_at) " <>
                "VALUES ($1, $2, $3, $4, $5, $6, (now() AT TIME ZONE 'UTC')) RETURNING id",
              [
                id,
                upload.content_type,
                byte_size(upload.bytes),
                upload.width,
                upload.height,
                upload.bytes
              ]
            ).rows

          file_id
        end

      query!(
        "UPDATE workshop_threads SET last_message_at = (now() AT TIME ZONE 'UTC') WHERE id = $1",
        [draft.thread_id]
      )

      # The docs its words mention, for each doc's "Mentioned in".
      if draft.kind == "text" and is_binary(draft.body),
        do: Workshop.Docs.Links.mentioned_in_message(id, draft.thread_id, draft.body)

      {id, file_ids}
    end)
    |> then(fn {:ok, {id, file_ids}} -> {:ok, id, file_ids} end)
    |> then(fn {:ok, id, file_ids} -> message(id) |> Map.put(:sent_file_ids, file_ids) end)
  end

  # The advisory lock every post with images takes for the store's total.
  @store_lock 7_302_118_042_001

  @doc """
  `post/1` under the budget, atomically: in one transaction, holding a
  lock for the account (and one for the store when it carries images),
  read its usage, ask `check` (`fn usage -> :ok | {:error, sentence}`) and
  only then write. Two posts at once cannot both pass a cap one of them
  would fill. `{:ok, message}` or `{:error, sentence}`.
  """
  def post_budgeted(draft, check) do
    repo().transaction(fn ->
      query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2({:workshop, draft.user_id})])
      if draft.uploads != [], do: query!("SELECT pg_advisory_xact_lock($1)", [@store_lock])
      held_by_builder!(draft)

      case check.(usage(draft.user_id)) do
        :ok -> post(draft)
        {:error, sentence} -> repo().rollback(sentence)
      end
    end)
  end

  # A builder's message (`agent_id`) lands only while that builder is
  # active and owns the thread: checked in the write's own transaction,
  # holding the thread's, the agent's and its person's rows (FOR SHARE), so
  # a revoke or a role taken waits for the write or wins before it. Else
  # nothing is written: `{:error, :gone}`.
  defp held_by_builder!(draft) do
    case Map.get(draft, :agent_id) do
      nil ->
        :ok

      agent_id ->
        held =
          query!(
            "SELECT 1 FROM workshop_threads t JOIN workshop_agents a ON a.id = t.agent_id " <>
              "JOIN users u ON u.id = a.user_id WHERE t.id = $1 AND a.id = $2 " <>
              "AND a.revoked_at IS NULL AND u.workshop_role IS NOT NULL FOR SHARE",
            [draft.thread_id, agent_id]
          ).num_rows == 1

        if not held, do: repo().rollback(:gone)
        :ok
    end
  end

  @doc """
  Answer a pending card, once: the update only matches while the state is
  `pending`, so a second answer (a double tap, another owner's tap, a race
  with a withdrawal) writes nothing. It also writes only while the
  answerer holds the owner role at that moment (a role taken between the
  door's check and the write lands nothing). True when this call wrote it.
  The answerer's role is stored as it is now.
  """
  def answer(id, state, user_id) when state in ["approved", "declined"] do
    query!(
      "UPDATE workshop_messages SET approval_state = $2, answered_by = $3::text::uuid, " <>
        "answered_role = (SELECT workshop_role FROM users WHERE id = $3::text::uuid), " <>
        "answered_at = (now() AT TIME ZONE 'UTC') " <>
        "WHERE id = $1 AND kind = 'approval' AND approval_state = 'pending' " <>
        "AND EXISTS (SELECT 1 FROM users WHERE id = $3::text::uuid AND workshop_role = 'owner')",
      [id, state, user_id]
    ).num_rows == 1
  end

  @doc "Spend an approved card: `spent_at` set once (a second call keeps the first time)."
  def spend(id) do
    query!(
      "UPDATE workshop_messages SET spent_at = coalesce(spent_at, (now() AT TIME ZONE 'UTC')) " <>
        "WHERE id = $1 AND kind = 'approval' AND approval_state = 'approved'",
      [id]
    )

    :ok
  end

  @doc """
  Withdraw a pending card, once: the update only matches while the state
  is `pending` (as `answer/3`'s does), so of a withdrawal and an answer at
  once only one writes. True when this call wrote it.
  """
  def withdraw(id) when is_integer(id) do
    query!(
      "UPDATE workshop_messages SET approval_state = 'withdrawn', " <>
        "withdrawn_at = (now() AT TIME ZONE 'UTC') " <>
        "WHERE id = $1 AND kind = 'approval' AND approval_state = 'pending'",
      [id]
    ).num_rows == 1
  end

  @doc "Move the reader's mark in a thread forward to a message id (never back)."
  def mark_read(user_id, thread_id, message_id),
    do: mark_read(user_id, thread_id, message_id, nil)

  @doc """
  The reader's mark: the message id only moves forward, and so does the
  moment they saw the reactions on their texts (`seen_ms`, epoch ms,
  exclusive; nil: now).
  """
  def mark_read(user_id, thread_id, message_id, seen_ms) do
    query!(
      "INSERT INTO workshop_reads (user_id, thread_id, last_read_message_id, reactions_seen_at) " <>
        "VALUES ($1::text::uuid, $2, $3, coalesce(to_timestamp($4::double precision / 1000) AT TIME ZONE 'UTC', " <>
        "(clock_timestamp() AT TIME ZONE 'UTC'))) " <>
        "ON CONFLICT (user_id, thread_id) DO UPDATE SET last_read_message_id = " <>
        "GREATEST(workshop_reads.last_read_message_id, EXCLUDED.last_read_message_id), " <>
        "reactions_seen_at = GREATEST(workshop_reads.reactions_seen_at, EXCLUDED.reactions_seen_at)",
      [user_id, thread_id, message_id, seen_ms]
    )

    :ok
  end

  @doc """
  An image held by a message, with its bytes. With `agent: true`, never
  one an aside holds.
  """
  def image(id, opts \\ []) when is_integer(id) do
    hide =
      if opts[:agent],
        do:
          " AND NOT EXISTS (SELECT 1 FROM workshop_messages m WHERE m.id = f.message_id AND m.aside)",
        else: ""

    case query!(
           "SELECT f.id, f.content_type, f.size, f.width, f.height, f.bytes, " <>
             "(SELECT m.thread_id FROM workshop_messages m WHERE m.id = f.message_id) FROM workshop_files f " <>
             "WHERE f.id = $1 AND f.message_id IS NOT NULL" <> hide,
           [id]
         ).rows do
      [[id, type, size, w, h, bytes, thread_id]] ->
        %{
          id: id,
          content_type: type,
          size: size,
          width: w,
          height: h,
          bytes: bytes,
          thread_id: thread_id
        }

      _ ->
        nil
    end
  end

  @doc """
  One person's reaction on a message, on or off: taken back when it is
  there, else left (one of a kind per person per message, the table's
  key). `:added` or `:removed`.
  """
  def toggle_reaction(message_id, user_id, reaction) do
    case query!(
           "WITH gone AS (DELETE FROM workshop_reactions WHERE message_id = $1 " <>
             "AND user_id = $2::text::uuid AND reaction = $3 RETURNING 1) " <>
             "INSERT INTO workshop_reactions (message_id, user_id, reaction, inserted_at) " <>
             "SELECT $1, $2::text::uuid, $3, (clock_timestamp() AT TIME ZONE 'UTC') WHERE NOT EXISTS (SELECT 1 FROM gone) " <>
             "ON CONFLICT DO NOTHING RETURNING 1",
           [message_id, user_id, reaction]
         ).num_rows do
      1 -> :added
      _ -> :removed
    end
  end

  @doc "Whether an approval card already carries `ref`."
  def card_ref_taken?(ref) do
    query!("SELECT 1 FROM workshop_messages WHERE kind = 'approval' AND approval_ref = $1", [ref]).num_rows >
      0
  end

  @doc """
  An account's messages and image bytes in the last day, and every stored
  image's bytes (`""` or nil: no account, only the store). Counted in
  Postgres, so every machine sees the same budget.
  """
  def usage(user_id) do
    [[total]] = query!("SELECT coalesce(sum(size), 0)::bigint FROM workshop_files", []).rows

    {messages, bytes} =
      if user_id in [nil, ""] do
        {0, 0}
      else
        [[m, b]] =
          query!(
            "SELECT count(DISTINCT m.id), coalesce(sum(f.size), 0)::bigint FROM workshop_messages m " <>
              "LEFT JOIN workshop_files f ON f.message_id = m.id " <>
              "WHERE m.user_id = $1::text::uuid AND m.inserted_at > (now() AT TIME ZONE 'UTC') - interval '1 day'",
            [user_id]
          ).rows

        {m, b}
      end

    %{day_messages: messages, day_bytes: bytes, total_bytes: total}
  end

  # ---------- Agents ----------

  @agent_cols "a.id, #{@agent_name}, a.kind, a.user_id::text, a.token_hash"

  defp agent_map([id, name, kind, user_id, hash]),
    do: %{id: id, name: name, kind: kind, user_id: user_id, token_hash: hash}

  @doc """
  The active agent whose token hashes to `hash` (sha256), or nil: never a
  revoked one, nor one whose person holds no role now.
  `%{id, name, kind, user_id, token_hash}`.
  """
  def agent_by_token_hash(hash) when is_binary(hash) do
    case query!(
           "SELECT #{@agent_cols} FROM workshop_agents a WHERE a.token_hash = $1 AND #{@active_agent}",
           [hash]
         ).rows do
      [row] -> agent_map(row)
      _ -> nil
    end
  end

  @doc "The id of the person's active builder, or nil: whose new threads it owns."
  def active_builder(user_id) when is_binary(user_id) do
    case query!(
           "SELECT a.id FROM workshop_agents a WHERE a.user_id = $1::text::uuid " <>
             "AND a.kind = 'builder' AND #{@active_agent}",
           [user_id]
         ).rows do
      [[id]] -> id
      _ -> nil
    end
  end

  def active_builder(_), do: nil

  @doc "The person's agent not yet revoked (active or not: their role may be gone), or nil."
  def unrevoked_agent(user_id) when is_binary(user_id) do
    case query!(
           "SELECT #{@agent_cols} FROM workshop_agents a WHERE a.user_id = $1::text::uuid AND a.revoked_at IS NULL",
           [user_id]
         ).rows do
      [row] -> agent_map(row)
      _ -> nil
    end
  end

  @doc """
  Write a new agent: `{:ok, agent}`, or `{:error, :person_has_one}` when
  the unique index refuses it (a race with another mint).
  """
  def insert_agent(user_id, kind, hash) do
    case repo().query(
           "INSERT INTO workshop_agents (kind, user_id, token_hash, inserted_at) " <>
             "VALUES ($1, $2::text::uuid, $3, (now() AT TIME ZONE 'UTC')) RETURNING id",
           [kind, user_id, hash]
         ) do
      {:ok, %{rows: [[id]]}} ->
        [row] = query!("SELECT #{@agent_cols} FROM workshop_agents a WHERE a.id = $1", [id]).rows
        {:ok, agent_map(row)}

      {:error, %Postgrex.Error{postgres: %{constraint: "workshop_agents_one_a_person"}}} ->
        {:error, :person_has_one}
    end
  end

  @doc "Revoke an agent: `revoked_at` set once. True when this call wrote it."
  def revoke_agent(id) when is_integer(id) do
    query!(
      "UPDATE workshop_agents SET revoked_at = (now() AT TIME ZONE 'UTC') WHERE id = $1 AND revoked_at IS NULL",
      [id]
    ).num_rows == 1
  end

  @doc "How many threads name this agent as their owner."
  def agent_thread_count(id) when is_integer(id) do
    [[n]] = query!("SELECT count(*) FROM workshop_threads WHERE agent_id = $1", [id]).rows
    n
  end

  @doc """
  Every agent ever minted, newest first: `%{id, name, kind, person,
  active, revoked, threads}` (`person` the account's username now, nil
  when the account is gone).
  """
  def agents do
    query!(
      "SELECT a.id, #{@agent_name}, a.kind, (SELECT u.name FROM users u WHERE u.id = a.user_id), " <>
        "#{@active_agent}, a.revoked_at IS NOT NULL, " <>
        "(SELECT count(*) FROM workshop_threads t WHERE t.agent_id = a.id) " <>
        "FROM workshop_agents a ORDER BY a.id DESC",
      []
    ).rows
    |> Enum.map(fn [id, name, kind, person, active, revoked, threads] ->
      %{
        id: id,
        name: name,
        kind: kind,
        person: person,
        active: active,
        revoked: revoked,
        threads: threads
      }
    end)
  end

  # ---------- My agent: presence, preferences, requests, events, moves ----------

  @doc "An agent's loop checked in now (`Workshop.Presence` throttles the calls)."
  def put_seen(key) when is_binary(key) do
    query!(
      "INSERT INTO workshop_presence (key, seen_at) VALUES ($1, (now() AT TIME ZONE 'UTC')) " <>
        "ON CONFLICT (key) DO UPDATE SET seen_at = EXCLUDED.seen_at",
      [key]
    )

    :ok
  end

  @doc "When an agent last checked in, in epoch ms, or nil."
  def seen_ms(key) when is_binary(key) do
    case query!(
           "SELECT (extract(epoch from seen_at) * 1000)::bigint FROM workshop_presence WHERE key = $1",
           [key]
         ).rows do
      [[ms]] -> ms
      _ -> nil
    end
  end

  @doc "A person's routing choice for the threads they start: auto (the default), mine or main."
  def route_pref(user_id) when is_binary(user_id) do
    case query!("SELECT route FROM workshop_agent_prefs WHERE user_id = $1::text::uuid", [user_id]).rows do
      [[route]] -> route
      _ -> "auto"
    end
  end

  def put_route_pref(user_id, route) when route in ["auto", "mine", "main"] do
    query!(
      "INSERT INTO workshop_agent_prefs (user_id, route, updated_at) VALUES ($1::text::uuid, $2, (now() AT TIME ZONE 'UTC')) " <>
        "ON CONFLICT (user_id) DO UPDATE SET route = EXCLUDED.route, updated_at = EXCLUDED.updated_at",
      [user_id, route]
    )

    :ok
  end

  @doc """
  The person's active builder with its last check-in and how many threads
  name it: `%{id, name, seen_ms, threads}` or nil.
  """
  def builder_of(user_id) when is_binary(user_id) do
    case query!(
           "SELECT a.id, #{@agent_name}, " <>
             "(SELECT (extract(epoch from p.seen_at) * 1000)::bigint FROM workshop_presence p WHERE p.key = 'builder:' || a.id::text), " <>
             "(SELECT count(*) FROM workshop_threads t WHERE t.agent_id = a.id) " <>
             "FROM workshop_agents a WHERE a.user_id = $1::text::uuid AND #{@active_agent}",
           [user_id]
         ).rows do
      [[id, name, seen, threads]] -> %{id: id, name: name, seen_ms: seen, threads: threads}
      _ -> nil
    end
  end

  @doc """
  Every unrevoked agent and its person, newest first (an owner's list in
  the panel): `%{id, name, user_id, active, seen_ms, threads}`.
  """
  def unrevoked_agents do
    query!(
      "SELECT a.id, #{@agent_name}, a.user_id::text, #{@active_agent}, " <>
        "(SELECT (extract(epoch from p.seen_at) * 1000)::bigint FROM workshop_presence p WHERE p.key = 'builder:' || a.id::text), " <>
        "(SELECT count(*) FROM workshop_threads t WHERE t.agent_id = a.id) " <>
        "FROM workshop_agents a WHERE a.revoked_at IS NULL ORDER BY a.id DESC",
      []
    ).rows
    |> Enum.map(fn [id, name, user_id, active, seen, threads] ->
      %{id: id, name: name, user_id: user_id, active: active, seen_ms: seen, threads: threads}
    end)
  end

  @doc "An unrevoked agent by id: `%{id, name, user_id}` or nil."
  def unrevoked_agent_by_id(id) when is_integer(id) do
    case query!(
           "SELECT #{@agent_cols} FROM workshop_agents a WHERE a.id = $1 AND a.revoked_at IS NULL",
           [id]
         ).rows do
      [row] -> row |> agent_map() |> Map.delete(:token_hash)
      _ -> nil
    end
  end

  @request_cols "r.id, r.user_id::text, r.state, r.decided_by::text, " <>
                  "(extract(epoch from r.inserted_at) * 1000)::bigint, " <>
                  "(extract(epoch from r.decided_at) * 1000)::bigint"

  defp request_map([id, user_id, state, decided_by, at_ms, decided_ms]),
    do: %{
      id: id,
      user_id: user_id,
      state: state,
      decided_by: decided_by,
      at_ms: at_ms,
      decided_ms: decided_ms
    }

  # An approval is good for this long; past it, it is as if never approved
  # (the one place this is decided: every read and the reveal use it).
  @approval_live "r.decided_at > (now() AT TIME ZONE 'UTC') - interval '24 hours'"

  # A request still open: pending, or approved within the day.
  @request_open "(r.state = 'pending' OR (r.state = 'approved' AND #{@approval_live}))"

  @doc "How long an approval waits for its member to reveal it, in hours."
  def approval_hours, do: 24

  @doc "The person's open request (pending, or approved within the day and not yet revealed), or nil."
  def open_request(user_id) when is_binary(user_id) do
    case query!(
           "SELECT #{@request_cols} FROM workshop_agent_requests r WHERE r.user_id = $1::text::uuid " <>
             "AND #{@request_open}",
           [user_id]
         ).rows do
      [row] -> request_map(row)
      _ -> nil
    end
  end

  @doc "A request by id, or nil."
  def request(id) when is_integer(id) do
    case query!("SELECT #{@request_cols} FROM workshop_agent_requests r WHERE r.id = $1", [id]).rows do
      [row] -> request_map(row)
      _ -> nil
    end
  end

  @doc "Every open request (pending, or approved and not yet revealed within the day), oldest first."
  def pending_requests do
    query!(
      "SELECT #{@request_cols} FROM workshop_agent_requests r WHERE #{@request_open} ORDER BY r.id",
      []
    ).rows
    |> Enum.map(&request_map/1)
  end

  @doc "File a request: `{:ok, request}`, or `{:error, :open}` when one is open (the unique index)."
  def insert_request(user_id) do
    # An approval past its day is void: the member may ask again.
    query!(
      "UPDATE workshop_agent_requests r SET state = 'void' WHERE r.user_id = $1::text::uuid " <>
        "AND r.state = 'approved' AND NOT (#{@approval_live})",
      [user_id]
    )

    case repo().query(
           "INSERT INTO workshop_agent_requests (user_id, state, inserted_at) " <>
             "VALUES ($1::text::uuid, 'pending', (now() AT TIME ZONE 'UTC')) RETURNING id",
           [user_id]
         ) do
      {:ok, %{rows: [[id]]}} ->
        {:ok, request(id)}

      {:error, %Postgrex.Error{postgres: %{constraint: "workshop_agent_requests_one_open"}}} ->
        {:error, :open}
    end
  end

  @doc """
  Answer a pending request, once (`WHERE state = 'pending'`), and only
  while the answerer is an owner at that moment. True when this wrote it.
  """
  def decide_request(id, state, owner_id) when state in ["approved", "declined"] do
    query!(
      "UPDATE workshop_agent_requests SET state = $2, decided_by = $3::text::uuid, " <>
        "decided_at = (now() AT TIME ZONE 'UTC') WHERE id = $1 AND state = 'pending' " <>
        "AND EXISTS (SELECT 1 FROM users WHERE id = $3::text::uuid AND workshop_role = 'owner')",
      [id, state, owner_id]
    ).num_rows == 1
  end

  @doc """
  An owner cancels an approval its member has not revealed (`WHERE state =
  'approved'`, under the same row as the reveal's lock, so of a cancel and
  a reveal only one lands), only while the canceller is an owner now.
  True when this wrote it.
  """
  def cancel_request(id, owner_id) do
    query!(
      "UPDATE workshop_agent_requests SET state = 'void' WHERE id = $1 AND state = 'approved' " <>
        "AND EXISTS (SELECT 1 FROM users WHERE id = $2::text::uuid AND workshop_role = 'owner')",
      [id, owner_id]
    ).num_rows == 1
  end

  @doc "Run `fun` in one transaction: `{:ok, value}`, or `{:error, reason}` from `rollback/1`."
  def transaction(fun), do: repo().transaction(fun)

  @doc "Abandon the transaction `transaction/1` runs, answering `{:error, reason}`."
  def rollback(reason), do: repo().rollback(reason)

  @doc "The account's role read under a share lock (a role change waits for the transaction)."
  def role_locked(user_id) when is_binary(user_id) do
    case query!("SELECT workshop_role FROM users WHERE id = $1::text::uuid FOR SHARE", [user_id]).rows do
      [[role]] -> role
      _ -> nil
    end
  end

  @doc """
  Reveal an approved request: in one transaction, holding the request's
  row, and only while it is approved, its approver is an owner now and its
  member holds a role now, write the agent with `hash` and mark the
  request revealed. `{:ok, agent}`, `{:error, :not_approved | :approver_gone
  | :no_role | :has_agent}`. An approver no longer an owner voids it.
  """
  def reveal_request(user_id, hash) do
    repo().transaction(fn ->
      case query!(
             "SELECT r.id, (SELECT workshop_role FROM users WHERE id = r.decided_by), " <>
               "(SELECT workshop_role FROM users WHERE id = r.user_id) " <>
               "FROM workshop_agent_requests r WHERE r.user_id = $1::text::uuid AND r.state = 'approved' " <>
               "AND #{@approval_live} FOR UPDATE OF r",
             [user_id]
           ).rows do
        [[id, "owner", role]] when role in ["owner", "member"] ->
          case insert_agent(user_id, "builder", hash) do
            {:ok, agent} ->
              query!(
                "UPDATE workshop_agent_requests SET state = 'revealed', agent_id = $2 WHERE id = $1",
                [id, agent.id]
              )

              # Its bell note in the same transaction: never an agent without it.
              event_id = add_agent_event("added", user_id, user_id, agent.id)
              Map.put(agent, :event_id, event_id)

            {:error, :person_has_one} ->
              repo().rollback(:has_agent)
          end

        [[id, _not_owner, role]] when role in ["owner", "member"] ->
          query!("UPDATE workshop_agent_requests SET state = 'void' WHERE id = $1", [id])
          :approver_gone

        [[_id, _, _]] ->
          repo().rollback(:no_role)

        [] ->
          repo().rollback(:not_approved)
      end
    end)
    |> case do
      {:ok, :approver_gone} -> {:error, :approver_gone}
      other -> other
    end
  end

  @doc "Record an agent event (the owners' bells): its id."
  def add_agent_event(kind, actor_id, subject_id, agent_id)
      when kind in ["added", "requested", "approved", "declined", "removed", "cancelled"] do
    [[id]] =
      query!(
        "INSERT INTO workshop_agent_events (kind, actor_id, subject_id, agent_id, inserted_at) " <>
          "VALUES ($1, $2::text::uuid, $3::text::uuid, $4, (now() AT TIME ZONE 'UTC')) RETURNING id",
        [kind, actor_id, subject_id, agent_id]
      ).rows

    id
  end

  @doc "How many agent events of these kinds this account caused in the last day (its budget)."
  def agent_events_today(actor_id, kinds) do
    [[n]] =
      query!(
        "SELECT count(*) FROM workshop_agent_events WHERE actor_id = $1::text::uuid AND kind = ANY($2) " <>
          "AND inserted_at > (now() AT TIME ZONE 'UTC') - interval '1 day'",
        [actor_id, kinds]
      ).rows

    n
  end

  # The agent events a reader's bell shows: every event someone else
  # caused, for an owner (now); for anyone, the events about them that
  # someone else caused (their request answered, their agent removed).
  @event_for """
  FROM workshop_agent_events e
  JOIN users u ON u.id = $1::text::uuid AND u.workshop_role IS NOT NULL
  LEFT JOIN workshop_agent_event_reads r ON r.user_id = u.id
  WHERE e.actor_id IS DISTINCT FROM u.id
    AND (u.workshop_role = 'owner' OR e.subject_id = u.id)
  """

  @doc """
  A reader's agent events for the bell, newest first, older than
  `before_ms` (0: now), at most `limit`: `%{id, kind, actor, subject,
  latest_ms, unread}` (`actor`, `subject`: names now, or nil).
  """
  def agent_bell_notes(user_id, before_ms, limit) do
    query!(
      "SELECT e.id, e.kind, (SELECT w.name FROM users w WHERE w.id = e.actor_id), " <>
        "(SELECT w.name FROM users w WHERE w.id = e.subject_id), " <>
        "(extract(epoch from e.inserted_at) * 1000)::bigint, e.id > coalesce(r.last_event_id, 0) " <>
        @event_for <>
        " AND ($2::bigint = 0 OR (extract(epoch from e.inserted_at) * 1000)::bigint < $2::bigint) " <>
        "ORDER BY e.id DESC LIMIT $3",
      [user_id, before_ms, limit]
    ).rows
    |> Enum.map(fn [id, kind, actor, subject, ms, unread] ->
      %{id: id, kind: kind, actor: actor, subject: subject, latest_ms: ms, unread: unread}
    end)
  end

  @doc "One agent event as the reader's bell has it (`agent_bell_notes/3`'s shape), or nil when it is not theirs."
  def agent_bell_entry(user_id, event_id) when is_binary(user_id) and is_integer(event_id) do
    query!(
      "SELECT e.id, e.kind, (SELECT w.name FROM users w WHERE w.id = e.actor_id), " <>
        "(SELECT w.name FROM users w WHERE w.id = e.subject_id), " <>
        "(extract(epoch from e.inserted_at) * 1000)::bigint, e.id > coalesce(r.last_event_id, 0) " <>
        @event_for <> " AND e.id = $2",
      [user_id, event_id]
    ).rows
    |> case do
      [[id, kind, actor, subject, ms, unread]] ->
        %{id: id, kind: kind, actor: actor, subject: subject, latest_ms: ms, unread: unread}

      _ ->
        nil
    end
  end

  @doc "How many agent events the reader has not read."
  def agent_bell_unread(user_id) do
    [[n]] =
      query!(
        "SELECT count(*) " <> @event_for <> " AND e.id > coalesce(r.last_event_id, 0)",
        [user_id]
      ).rows

    n
  end

  @doc "The reader's mark in the agent events moves forward to `event_id` (never back, never past the newest event the reader may see)."
  def mark_agent_events(user_id, event_id) do
    # Never past the newest event this reader may see at or below the id:
    # an id from the future marks nothing ahead; none, nothing written.
    query!(
      "INSERT INTO workshop_agent_event_reads (user_id, last_event_id) " <>
        "SELECT u.id, max(e.id) " <>
        @event_for <>
        " AND e.id <= $2 GROUP BY u.id " <>
        "ON CONFLICT (user_id) DO UPDATE SET last_event_id = " <>
        "GREATEST(workshop_agent_event_reads.last_event_id, EXCLUDED.last_event_id)",
      [user_id, event_id]
    )

    :ok
  end

  @doc """
  Move a thread to `agent_id` (nil: the deployer), and write the move's
  line by `mover_id` with `body`, in one transaction: the thread's owner
  changes and the line lands together. A builder target must still be
  active as it is written (else nothing: `{:error, :gone}`). `{:ok,
  message}`.
  """
  def move_thread(thread_id, agent_id, mover_id, body, check \\ fn _ -> :ok end) do
    repo().transaction(fn ->
      # A move's line is a message row like any other: the mover's day's
      # budget, under their lock (as `post_budgeted/2`).
      query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2({:workshop, mover_id})])

      case check.(usage(mover_id)) do
        :ok -> :ok
        {:error, sentence} -> repo().rollback({:budget, sentence})
      end

      moved =
        query!(
          "UPDATE workshop_threads SET agent_id = $2 WHERE id = $1 " <>
            "AND ($2::bigint IS NULL OR EXISTS " <>
            "(SELECT 1 FROM workshop_agents a WHERE a.id = $2 AND #{@active_agent}))",
          [thread_id, agent_id]
        ).num_rows

      if moved != 1, do: repo().rollback(:gone)

      post(%{
        thread_id: thread_id,
        user_id: mover_id,
        kind: "move",
        body: body,
        replies: [],
        card: nil,
        answer_of: nil,
        uploads: [],
        move_agent_id: agent_id
      })
    end)
  end

  # ---------- Telegram (an owner's own bot) ----------

  @tg_cols "user_id::text, token_box, bot_username, chat_id, code_hash, " <>
             "(extract(epoch from code_expires_at) * 1000)::bigint, enabled, excerpt, problem"

  defp tg_map([user_id, box, bot, chat_id, code_hash, expires_ms, enabled, excerpt, problem]) do
    %{
      user_id: user_id,
      box: box,
      bot: bot,
      chat_id: chat_id,
      code_hash: code_hash,
      code_expires_ms: expires_ms,
      enabled: enabled,
      excerpt: excerpt,
      problem: problem
    }
  end

  @doc """
  An account's Telegram row: `%{user_id, box, bot, chat_id, code_hash,
  code_expires_ms, enabled, excerpt, problem}` (`box` the sealed token:
  never in clear), or nil.
  """
  def telegram(user_id) when is_binary(user_id) do
    case query!(
           "SELECT #{@tg_cols} FROM workshop_telegram WHERE user_id = $1::text::uuid",
           [user_id]
         ).rows do
      [row] -> tg_map(row)
      _ -> nil
    end
  end

  # Every write of an owner's Telegram lands only while they are an owner
  # at that moment, in the same statement: a demotion while Telegram was
  # being asked (a getMe, a getUpdates) wins, and nothing is written.
  @owner_now "EXISTS (SELECT 1 FROM users u WHERE u.id = $1::text::uuid AND u.workshop_role = 'owner')"

  @doc """
  A bot connected (or connected again): its sealed token and username,
  and a fresh pairing code's digest, valid `minutes`; any chat paired
  before is forgotten (a new bot is a new chat), delivery on, no problem.
  The excerpt switch stays as the owner left it. Only while the account is
  an owner as it is written: whether it was.
  """
  def put_telegram_bot(user_id, box, bot, code_hash, minutes) do
    query!(
      "INSERT INTO workshop_telegram (user_id, token_box, bot_username, chat_id, code_hash, " <>
        "code_expires_at, enabled, excerpt, problem, updated_at) " <>
        "SELECT $1::text::uuid, $2, $3, NULL, $4, (now() AT TIME ZONE 'UTC') + make_interval(mins => $5), " <>
        "true, false, NULL, (now() AT TIME ZONE 'UTC') WHERE #{@owner_now} " <>
        "ON CONFLICT (user_id) DO UPDATE SET token_box = EXCLUDED.token_box, " <>
        "bot_username = EXCLUDED.bot_username, chat_id = NULL, code_hash = EXCLUDED.code_hash, " <>
        "code_expires_at = EXCLUDED.code_expires_at, enabled = true, problem = NULL, " <>
        "updated_at = EXCLUDED.updated_at",
      [user_id, box, bot, code_hash, minutes]
    ).num_rows == 1
  end

  @doc "A fresh pairing code's digest for a connected bot, valid `minutes` (the one before it no longer counts); an owner's only."
  def put_telegram_code(user_id, code_hash, minutes) do
    query!(
      "UPDATE workshop_telegram SET code_hash = $2, " <>
        "code_expires_at = (now() AT TIME ZONE 'UTC') + make_interval(mins => $3), " <>
        "updated_at = (now() AT TIME ZONE 'UTC') WHERE user_id = $1::text::uuid AND #{@owner_now}",
      [user_id, code_hash, minutes]
    ).num_rows == 1
  end

  @doc """
  Pair the chat that sent the code: only while that very code is the one
  waiting and has not expired, the account is an owner, and once (the
  code goes in the same statement: a second use finds none). Delivery on,
  no problem. Whether it bound.
  """
  def bind_telegram(user_id, chat_id, code_hash) do
    query!(
      "UPDATE workshop_telegram SET chat_id = $2, code_hash = NULL, code_expires_at = NULL, " <>
        "enabled = true, problem = NULL, updated_at = (now() AT TIME ZONE 'UTC') " <>
        "WHERE user_id = $1::text::uuid AND code_hash = $3 " <>
        "AND code_expires_at > (now() AT TIME ZONE 'UTC') AND #{@owner_now}",
      [user_id, chat_id, code_hash]
    ).num_rows == 1
  end

  @doc "The owner's switches: delivery on or off (a problem is cleared when they turn it on again), the excerpt; an owner's only."
  def set_telegram(user_id, enabled, excerpt) when is_boolean(enabled) and is_boolean(excerpt) do
    query!(
      "UPDATE workshop_telegram SET enabled = $2, excerpt = $3, " <>
        "problem = CASE WHEN $2 AND NOT enabled THEN NULL ELSE problem END, " <>
        "updated_at = (now() AT TIME ZONE 'UTC') WHERE user_id = $1::text::uuid AND #{@owner_now}",
      [user_id, enabled, excerpt]
    ).num_rows == 1
  end

  @doc "Telegram refused (401, 403): delivery off for this owner, and why, for the panel."
  def telegram_refused(user_id, problem) when problem in ["refused"] do
    query!(
      "UPDATE workshop_telegram SET enabled = false, problem = $2, " <>
        "updated_at = (now() AT TIME ZONE 'UTC') WHERE user_id = $1::text::uuid",
      [user_id, problem]
    )

    :ok
  end

  @doc "Forget the bot: its token and chat, gone."
  def delete_telegram(user_id) do
    query!("DELETE FROM workshop_telegram WHERE user_id = $1::text::uuid", [user_id])
    :ok
  end

  @doc """
  The owners whose Telegram is on: paired, delivery on, and an owner now
  (`users.workshop_role`, read at this moment: a member, or an account
  with no role, gets nothing whatever its row says). `[%{user_id,
  excerpt}]`; no token.
  """
  def telegram_owners do
    query!(
      "SELECT t.user_id::text, t.excerpt FROM workshop_telegram t " <>
        "JOIN users u ON u.id = t.user_id AND u.workshop_role = 'owner' " <>
        "WHERE t.enabled AND t.chat_id IS NOT NULL",
      []
    ).rows
    |> Enum.map(fn [id, excerpt] -> %{user_id: id, excerpt: excerpt} end)
  end

  @doc "Where one send goes, asked again as it leaves: `%{box, chat_id}` while the owner is still one and delivery is on; else nil."
  def telegram_destination(user_id) when is_binary(user_id) do
    case query!(
           "SELECT t.token_box, t.chat_id FROM workshop_telegram t " <>
             "JOIN users u ON u.id = t.user_id AND u.workshop_role = 'owner' " <>
             "WHERE t.user_id = $1::text::uuid AND t.enabled AND t.chat_id IS NOT NULL",
           [user_id]
         ).rows do
      [[box, chat_id]] -> %{box: box, chat_id: chat_id}
      _ -> nil
    end
  end

  @doc "A pairing's destination: the chat just bound, whatever the switch (the hello proves it works)."
  def telegram_paired(user_id) when is_binary(user_id) do
    case query!(
           "SELECT t.token_box, t.chat_id FROM workshop_telegram t " <>
             "JOIN users u ON u.id = t.user_id AND u.workshop_role = 'owner' " <>
             "WHERE t.user_id = $1::text::uuid AND t.chat_id IS NOT NULL",
           [user_id]
         ).rows do
      [[box, chat_id]] -> %{box: box, chat_id: chat_id}
      _ -> nil
    end
  end

  @doc "One call to Telegram's Bot API through the configured client (`Workshop.Telegram.Http`)."
  def telegram_call(method, secret, params, timeout_ms \\ nil) do
    Config.telegram_http().call(
      method,
      secret,
      params,
      timeout_ms || Keyword.fetch!(Config.telegram_tuning(), :timeout_ms)
    )
  end

  @doc """
  Something rang a bell (`Workshop.Bell.rang/1`): handed to the outbox
  (`Workshop.Telegram.Outbox`), which never blocks the caller.
  """
  def ring(event) do
    # A host that has not turned Telegram on pays nothing.
    if Workshop.Telegram.available?(), do: Workshop.Telegram.Outbox.push({:rang, event})
    :ok
  end

  @doc "A pairing's hello, handed to the outbox."
  def telegram_hello(user_id) do
    Workshop.Telegram.Outbox.push({:hello, user_id})
    :ok
  end

  # ---------- Broadcasts ----------

  @doc """
  Say something across the cluster: `{:thread, id, event, payload}` on a
  thread's channel, `{:lobby, payload}` on every role-holder's lobby, or
  `:inbox` to wake the agent's waiting inbox reads. Payloads are terms
  that encode to JSON objects; they travel as plain maps.
  """
  def announce({:thread, thread_id, event, payload}) do
    Phoenix.Channel.Server.broadcast(
      Config.pubsub(),
      "workshop:#{thread_id}",
      event,
      Workshop.Json.plain(payload)
    )

    :ok
  end

  def announce({:lobby, payload}) do
    Phoenix.Channel.Server.broadcast(
      Config.pubsub(),
      "workshop:lobby",
      "activity",
      Workshop.Json.plain(payload)
    )

    :ok
  end

  def announce(:inbox) do
    Phoenix.PubSub.broadcast(Config.pubsub(), @inbox_topic, :workshop_inbox)
    :ok
  end

  # One reader's own lobby channels only (`workshop_reader:<user id>`):
  # what is that reader's alone, such as their read marks moving.
  def announce({:reader, user_id, event, payload}) do
    Phoenix.PubSub.broadcast(
      Config.pubsub(),
      "workshop_reader:" <> user_id,
      {:workshop_reader, event, Workshop.Json.plain(payload)}
    )

    :ok
  end

  def subscribe_inbox do
    Phoenix.PubSub.subscribe(Config.pubsub(), @inbox_topic)
    :ok
  end

  @doc "Stop listening and drop any wake-up already heard."
  def unsubscribe_inbox do
    Phoenix.PubSub.unsubscribe(Config.pubsub(), @inbox_topic)
    drain()
  end

  @doc "Wait for a wake-up, up to `ms`; any queued ones are drained."
  def await_inbox(ms) do
    receive do
      :workshop_inbox -> drain()
    after
      ms -> :ok
    end
  end

  defp drain do
    receive do
      :workshop_inbox -> drain()
    after
      0 -> :ok
    end
  end

  # ---------- The bell ----------

  # A thread's news for one reader: the agent's newest text or card; the
  # newest aside by someone else that tags the reader (a note); and the
  # newest reaction by someone else on a text the reader wrote (a reaction
  # note; with how many people and messages reacted since the reader last
  # saw them, `reactions_seen_at`). The entry is the newest of the three by
  # its moment (a reaction is no message, so the three meet on time). An
  # archived thread keeps its entry for an owner while the agent's newest
  # is a card still waiting, and for anyone while a note or a reaction in
  # it is unread. A reaction taken back is simply gone from the rows: its
  # note goes with it.
  @mine_reacted "FROM workshop_reactions y JOIN workshop_messages n ON n.id = y.message_id " <>
                  "WHERE n.thread_id = t.id AND n.user_id = u.id AND n.kind = 'text' AND y.user_id <> u.id"

  @bell_news """
  FROM workshop_threads t
  JOIN users u ON u.id = $1::text::uuid AND u.workshop_role IS NOT NULL
  LEFT JOIN workshop_reads r ON r.user_id = u.id AND r.thread_id = t.id
  LEFT JOIN LATERAL (
    SELECT m.id, m.kind, m.inserted_at, m.approval_state, m.body, m.approval_title FROM workshop_messages m
     WHERE m.thread_id = t.id AND m.author_kind = 'agent' AND m.kind IN ('text', 'approval')
     ORDER BY m.id DESC LIMIT 1
  ) agent ON true
  LEFT JOIN LATERAL (
    SELECT m.id, m.inserted_at, m.user_id, m.body FROM workshop_messages m
      JOIN workshop_tags g ON g.message_id = m.id AND g.user_id = u.id
     WHERE m.thread_id = t.id AND m.aside AND m.user_id IS DISTINCT FROM u.id
     ORDER BY m.id DESC LIMIT 1
  ) note ON true
  LEFT JOIN LATERAL (
    SELECT y.inserted_at, y.user_id, y.reaction, n.body #{@mine_reacted}
     ORDER BY y.inserted_at DESC LIMIT 1
  ) rx ON true
  LEFT JOIN LATERAL (
    SELECT count(DISTINCT y.user_id) AS people, count(DISTINCT y.message_id) AS messages
      #{@mine_reacted} AND y.inserted_at >= coalesce(r.reactions_seen_at, '-infinity'::timestamp)
  ) fresh ON true
  CROSS JOIN LATERAL (
    SELECT (note.id IS NOT NULL AND (agent.id IS NULL OR note.id > agent.id)) AS is_note,
           GREATEST(agent.id, note.id) AS id
  ) newest
  CROSS JOIN LATERAL (
    SELECT rx.inserted_at IS NOT NULL
           AND rx.inserted_at >= coalesce(CASE WHEN newest.is_note THEN note.inserted_at ELSE agent.inserted_at END,
                                          '-infinity'::timestamp) AS is_rx,
           ((newest.id > coalesce(r.last_read_message_id, 0)) IS TRUE OR fresh.people > 0) AS unread
  ) what
  WHERE (newest.id IS NOT NULL OR rx.inserted_at IS NOT NULL)
    AND (t.archived_at IS NULL
         OR (u.workshop_role = 'owner' AND agent.approval_state = 'pending')
         OR note.id > coalesce(r.last_read_message_id, 0)
         OR fresh.people > 0)
  """

  @bell_at "(extract(epoch from CASE WHEN what.is_rx THEN rx.inserted_at WHEN newest.is_note THEN note.inserted_at ELSE agent.inserted_at END) * 1000)::bigint"

  @bell_cols "t.id, t.title, #{@bell_at}, " <>
               "NOT what.is_rx AND NOT newest.is_note AND agent.kind = 'approval' AND agent.approval_state IS NOT DISTINCT FROM 'pending', " <>
               "what.unread, " <>
               "CASE WHEN newest.is_note AND NOT what.is_rx THEN coalesce((SELECT w.name FROM users w WHERE w.id = note.user_id), 'Someone') END, " <>
               "CASE WHEN what.is_rx THEN coalesce((SELECT w.name FROM users w WHERE w.id = rx.user_id), 'Someone') END, " <>
               "rx.reaction, fresh.people, fresh.messages, " <>
               "CASE WHEN what.is_rx THEN left(rx.body, 600) WHEN newest.is_note THEN left(note.body, 600) " <>
               "WHEN agent.kind = 'approval' THEN agent.approval_title ELSE left(agent.body, 600) END"

  @doc """
  The bell's entries: threads whose news (the agent's newest text or card,
  the newest aside tagging the reader by someone else, or the newest
  reaction by someone else on the reader's own text) is after the
  reader's mark, newest first, older than `before_ms` (0: now; clamped by
  `Workshop.Bell`; compared as the `latest_ms` each entry carries, so a
  page's last entry is never on the next), at most `limit`. Nothing for an
  account with no role. `approval` is true only for a card still waiting
  (and the entry not a newer note); `note_by` is the name of who left the
  note, when the entry is one; for a reaction, `reacted_by`, `reaction`
  (its key), `reactors` (how many people reacted since the reader last saw
  them, at least 1) and `reacted_messages` (on how many of their texts);
  `words`, the words of what rang (the agent's text or the card's title,
  the note, or the text reacted to), at most 600 characters.
  """
  def bell_notes(user_id, before_ms, limit) do
    query!(
      "SELECT #{@bell_cols} " <>
        @bell_news <>
        " AND ($2::bigint = 0 OR #{@bell_at} < $2::bigint) " <>
        "ORDER BY #{@bell_at} DESC, t.id DESC LIMIT $3",
      [user_id, before_ms, limit]
    ).rows
    |> Enum.map(&bell_row/1)
  end

  @doc """
  The reader's bell entry for one thread, as `bell_notes/3` reads it, or
  nil when the thread has no news for them (`Workshop.Bell.entry/2`: what
  an owner's Telegram is told, and nothing more).
  """
  def bell_entry(user_id, thread_id) when is_binary(user_id) and is_integer(thread_id) do
    case query!("SELECT #{@bell_cols} " <> @bell_news <> " AND t.id = $2", [user_id, thread_id]).rows do
      [row] -> bell_row(row)
      _ -> nil
    end
  end

  defp bell_row([
         id,
         title,
         ms,
         approval,
         unread,
         note_by,
         reacted_by,
         reaction,
         people,
         msgs,
         words
       ]) do
    %{
      thread_id: id,
      title: title,
      latest_ms: ms,
      approval: approval == true,
      unread: unread,
      note_by: note_by,
      reacted_by: reacted_by,
      reaction: reacted_by && reaction,
      reactors: max(people || 0, 1),
      reacted_messages: max(msgs || 0, 1),
      words: words || ""
    }
  end

  @doc "How many threads have such news (0 for no role)."
  def bell_unread(user_id) do
    [[n]] =
      query!(
        "SELECT count(*) " <> @bell_news <> " AND what.unread",
        [user_id]
      ).rows

    n
  end

  @doc """
  Mark a thread read up to its newest message at or before `at_ms`, and
  its reactions on the reader's texts seen up to the same moment.
  """
  def bell_mark(user_id, thread_id, at_ms) do
    case query!(
           "SELECT max(id) FROM workshop_messages WHERE thread_id = $1 " <>
             "AND inserted_at < (to_timestamp(($2::bigint + 1)::double precision / 1000) AT TIME ZONE 'UTC')",
           [thread_id, at_ms]
         ).rows do
      [[id]] when is_integer(id) -> mark_read(user_id, thread_id, id, at_ms + 1)
      _ -> :ok
    end
  end

  # ---------- Releases ----------

  @release_cols """
  id, version, number, sha, body, thread_ids,
  (extract(epoch from shipped_at) * 1000)::bigint,
  (extract(epoch from inserted_at) * 1000)::bigint
  """

  @doc """
  The releases, newest first (by number), each numbered below `before`
  (nil: the newest), at most `limit`. Each carries the threads it names as
  `%{id, title}` (titles as they are now; a thread gone is left out).
  """
  def releases(before, limit) do
    {where, params} =
      case before do
        nil -> {"", [limit]}
        n -> {" WHERE number < $2", [limit, n]}
      end

    rows =
      query!(
        "SELECT #{@release_cols} FROM workshop_releases#{where} ORDER BY number DESC LIMIT $1",
        params
      ).rows

    ids = rows |> Enum.flat_map(fn [_, _, _, _, _, ids, _, _] -> ids end) |> Enum.uniq()
    titles = thread_titles(ids)

    linked =
      rows
      |> Enum.flat_map(fn [_, _, _, _, body, _, _, _] -> Workshop.Rules.links(body) end)
      |> Enum.uniq()
      |> Workshop.Docs.Links.resolve()

    Enum.map(rows, &release_map(&1, titles, linked))
  end

  defp thread_titles([]), do: %{}

  defp thread_titles(ids) do
    query!("SELECT id, title FROM workshop_threads WHERE id = ANY($1)", [ids]).rows
    |> Map.new(fn [id, title] -> {id, title} end)
  end

  defp release_map(row, titles, linked \\ nil)

  defp release_map(
         [id, version, number, sha, body, thread_ids, shipped_ms, inserted_ms],
         titles,
         linked
       ) do
    pairs = Workshop.Rules.links(body)
    linked = linked || Workshop.Docs.Links.resolve(pairs)

    %{
      links: Workshop.Docs.Links.of(pairs, linked),
      id: id,
      version: version,
      number: number,
      sha: sha,
      body: body,
      threads:
        for(t <- thread_ids, Map.has_key?(titles, t), do: %{id: t, title: Map.fetch!(titles, t)}),
      shipped_ms: shipped_ms,
      inserted_ms: inserted_ms
    }
  end

  @doc """
  Write a release, or replace the one with its version (its words, commit,
  threads and time; `inserted_at` is kept). Answers it as read back.
  """
  def put_release(%{version: version} = draft) do
    [[_, _, _, _, _, ids, _, _] = row] =
      query!(
        "INSERT INTO workshop_releases " <>
          "(version, number, sha, body, thread_ids, shipped_at, inserted_at, updated_at) " <>
          "VALUES ($1, $2, $3, $4, $5, (to_timestamp($6::bigint::double precision / 1000) AT TIME ZONE 'UTC'), " <>
          "(now() AT TIME ZONE 'UTC'), (now() AT TIME ZONE 'UTC')) " <>
          "ON CONFLICT (version) DO UPDATE SET sha = EXCLUDED.sha, body = EXCLUDED.body, " <>
          "thread_ids = EXCLUDED.thread_ids, shipped_at = EXCLUDED.shipped_at, " <>
          "updated_at = EXCLUDED.updated_at " <>
          "RETURNING #{@release_cols}",
        [version, draft.number, draft.sha, draft.body, draft.thread_ids, draft.shipped_ms]
      ).rows

    [id | _] = row
    Workshop.Docs.Links.mentioned_in_release(id, draft.body)
    release_map(row, thread_titles(ids))
  end

  @doc """
  The commit this node's build was made from (the environment variable
  `Workshop.Config.build_sha_env/0` names), or "" when unset. Per node:
  mid-roll, two machines may run two builds.
  """
  def build_sha, do: System.get_env(Config.build_sha_env()) || ""
end
