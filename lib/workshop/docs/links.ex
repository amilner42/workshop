defmodule Workshop.Docs.Links do
  @moduledoc """
  Docs in the chat (docs/workshop.md, "Docs in the chat"): what a
  message's or a release's `#doc:`, `#view:` and `#query:` references
  stand for now (`resolve/1`), where each doc is mentioned
  (`workshop_doc_mentions`, written with the message or release that
  mentions it), and a doc's changes recorded against a thread
  (`workshop_doc_events`: a quiet line in its flow, not a message).
  """

  alias Workshop.Config

  defp query!(sql, params), do: Config.repo().query!(sql, params)

  @now "(now() AT TIME ZONE 'UTC')"
  defp ms(col), do: "(extract(epoch from #{col}) * 1000)::bigint"

  # ---------- References ----------

  @doc """
  The titles of the references that exist now, keyed by `{kind, key}`: a
  current, undeleted doc's title; a view's name; a current, undeleted
  saved query's name. A reference to nothing is not in the map (its words
  stay words).
  """
  def resolve([]), do: %{}

  def resolve(pairs) do
    keys = fn kind -> for {^kind, key} <- pairs, do: key end

    docs =
      case keys.("doc") do
        [] ->
          []

        slugs ->
          query!(
            "SELECT slug, title FROM workshop_docs WHERE NOT superseded AND deleted_at IS NULL AND slug = ANY($1)",
            [slugs]
          ).rows
          |> Enum.map(fn [k, t] -> {{"doc", k}, t} end)
      end

    views =
      case keys.("view") do
        [] ->
          []

        slugs ->
          query!("SELECT slug, name FROM workshop_doc_views WHERE slug = ANY($1)", [slugs]).rows
          |> Enum.map(fn [k, t] -> {{"view", k}, t} end)
      end

    queries =
      case keys.("query") do
        [] ->
          []

        names ->
          query!(
            "SELECT name FROM workshop_queries WHERE NOT superseded AND deleted_at IS NULL AND name = ANY($1)",
            [names]
          ).rows
          |> Enum.map(fn [k] -> {{"query", k}, k} end)
      end

    Map.new(docs ++ views ++ queries)
  end

  @doc "A text's references that exist, in the order written: `[%{kind, key, title}]`."
  def of(pairs, titles) do
    for {kind, key} = pair <- pairs,
        title = Map.get(titles, pair),
        title != nil,
        do: %{kind: kind, key: key, title: title}
  end

  # ---------- Mentions ----------

  @doc """
  Record the docs a message's words mention (`#doc:<slug>` of a current
  doc), in the message's own transaction.
  """
  def mentioned_in_message(message_id, thread_id, words) do
    for slug <- doc_slugs(words) do
      query!(
        "INSERT INTO workshop_doc_mentions (doc_slug, message_id, thread_id, inserted_at) " <>
          "SELECT $1, $2, $3, #{@now} WHERE EXISTS " <>
          "(SELECT 1 FROM workshop_docs WHERE slug = $1 AND NOT superseded)",
        [slug, message_id, thread_id]
      )
    end

    :ok
  end

  @doc "Record the docs a release's words mention, replacing what it mentioned before."
  def mentioned_in_release(release_id, words) do
    query!("DELETE FROM workshop_doc_mentions WHERE release_id = $1", [release_id])

    for slug <- doc_slugs(words) do
      query!(
        "INSERT INTO workshop_doc_mentions (doc_slug, release_id, inserted_at) " <>
          "SELECT $1, $2, #{@now} WHERE EXISTS " <>
          "(SELECT 1 FROM workshop_docs WHERE slug = $1 AND NOT superseded)",
        [slug, release_id]
      )
    end

    :ok
  end

  defp doc_slugs(words), do: for({"doc", slug} <- Workshop.Rules.links(words), do: slug)

  @doc "The most a doc's page lists of where it is mentioned."
  def max_mentions, do: 10

  @doc """
  Where a doc is mentioned, newest first: each release once (`{release,
  version}`) and each thread once (`{thread, id, title}`), at most
  `max_mentions/0`. A thread that holds only asides is a person's to read,
  as every thread is (a doc's page is people's).
  """
  def mentions(slug) do
    query!(
      "SELECT kind, release_version, thread_id, thread_title, at FROM (" <>
        "SELECT DISTINCT ON (coalesce(m.thread_id, -m.release_id)) " <>
        "CASE WHEN m.release_id IS NULL THEN 'thread' ELSE 'release' END AS kind, " <>
        "r.version AS release_version, t.id AS thread_id, t.title AS thread_title, " <>
        "#{ms("m.inserted_at")} AS at, m.id AS mid FROM workshop_doc_mentions m " <>
        "LEFT JOIN workshop_releases r ON r.id = m.release_id " <>
        "LEFT JOIN workshop_threads t ON t.id = m.thread_id " <>
        "WHERE m.doc_slug = $1 ORDER BY coalesce(m.thread_id, -m.release_id), m.id DESC) x " <>
        "ORDER BY at DESC, mid DESC LIMIT $2",
      [slug, max_mentions()]
    ).rows
    |> Enum.map(fn
      ["release", version, _, _, at] -> %{kind: "release", version: version, at_ms: at}
      ["thread", _, id, title, at] -> %{kind: "thread", id: id, title: title, at_ms: at}
    end)
  end

  # ---------- A doc's changes in a thread ----------

  @doc """
  Record a doc's change against a thread, or fold it into the thread's
  last line when that line is the same doc's by the same agent and nothing
  was written in the thread since (`changes` counts them; the why is the
  latest). Answers the line as `event/1` reads it.
  """
  def record_event(thread_id, slug, change, why, {kind, agent_id}) do
    {:ok, id} =
      Config.repo().transaction(fn ->
        query!(
          "SELECT pg_advisory_xact_lock(hashtext('workshop_doc_events:' || $1::bigint::text))",
          [
            thread_id
          ]
        )

        [[newest]] =
          query!(
            "SELECT coalesce(max(id), 0) FROM workshop_messages WHERE thread_id = $1",
            [thread_id]
          ).rows

        last =
          query!(
            "SELECT e.id FROM workshop_doc_events e WHERE e.thread_id = $1 AND e.doc_slug = $2 " <>
              "AND e.actor_kind = $3 AND e.actor_agent IS NOT DISTINCT FROM $4 " <>
              "AND e.id = (SELECT max(id) FROM workshop_doc_events WHERE thread_id = $1) " <>
              "AND e.after_message = $5",
            [thread_id, slug, kind, agent_id, newest]
          ).rows

        case last do
          [[id]] ->
            query!(
              "UPDATE workshop_doc_events SET changes = changes + 1, why = $2, " <>
                "change = CASE WHEN change = 'created' AND $3 <> 'deleted' THEN 'created' ELSE $3 END, " <>
                "updated_at = #{@now} WHERE id = $1",
              [id, why, change]
            )

            id

          [] ->
            [[id]] =
              query!(
                "INSERT INTO workshop_doc_events (thread_id, doc_slug, change, why, actor_kind, actor_agent, " <>
                  "after_message, inserted_at, updated_at) VALUES ($1, $2, $3, $4, $5, $6, $7, #{@now}, #{@now}) " <>
                  "RETURNING id",
                [thread_id, slug, change, why, kind, agent_id, newest]
              ).rows

            id
        end
      end)

    event(id)
  end

  @event_cols """
  e.id, e.thread_id, e.doc_slug, d.title, e.change, e.why, e.actor_kind, e.actor_agent,
  (SELECT u.name FROM workshop_agents a JOIN users u ON u.id = a.user_id WHERE a.id = e.actor_agent),
  e.changes, #{"(extract(epoch from e.inserted_at) * 1000)::bigint"}, #{"(extract(epoch from e.updated_at) * 1000)::bigint"},
  e.after_message
  """

  @event_from "FROM workshop_doc_events e LEFT JOIN workshop_docs d ON d.slug = e.doc_slug " <>
                "AND NOT d.superseded AND d.deleted_at IS NULL"

  @doc "One line, by id."
  def event(id) do
    query!("SELECT #{@event_cols} #{@event_from} WHERE e.id = $1", [id]).rows
    |> Enum.map(&event_row/1)
    |> List.first()
  end

  @doc """
  A thread's lines that stand after a message from `from_id` (0: the
  start) up to `to_id` (nil: the newest, and the lines after it), in the
  flow's order, at most 200: the flow a page of messages covers.
  """
  def events(thread_id, from_id, to_id \\ nil) do
    query!(
      "SELECT #{@event_cols} #{@event_from} WHERE e.thread_id = $1 " <>
        "AND e.after_message >= $2 AND ($3::bigint IS NULL OR e.after_message < $3) " <>
        "ORDER BY e.after_message, e.id LIMIT 200",
      [thread_id, from_id, to_id]
    ).rows
    |> Enum.map(&event_row/1)
  end

  defp event_row([
         id,
         thread_id,
         slug,
         title,
         change,
         why,
         kind,
         agent,
         person,
         changes,
         at,
         updated,
         after_id
       ]) do
    %{
      id: id,
      thread_id: thread_id,
      slug: slug,
      title: title,
      change: change,
      why: why,
      by:
        case kind do
          "builder" -> %{kind: "builder", id: agent, name: (person || "Someone") <> "'s agent"}
          _ -> %{kind: "deployer", id: nil, name: "The agent"}
        end,
      changes: changes,
      at_ms: at,
      updated_ms: updated,
      after_id: after_id
    }
  end
end
