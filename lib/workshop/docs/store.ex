defmodule Workshop.Docs.Store do
  @moduledoc """
  Docs' IO (docs/workshop.md, "Docs"): the rows of `workshop_docs` (every
  version of every doc) and `workshop_doc_tags`. Decisions are
  `Workshop.Docs`'s; this reads and writes, each write one transaction.

  **A version is a row.** A save locks the doc's current row (`FOR
  UPDATE`), checks the version the writer read (`base`: else `{:changed,
  current}`), marks it superseded and inserts the next version; the unique
  indexes (one current row a doc, one current slug) make a lost race fail
  rather than fork. A delete and an undelete are versions too, so every
  act on a doc carries who and why.

  **A tag's rename or removal** changes the tag on every doc's current row
  only: past versions keep the tags they had (docs/workshop.md, "Docs",
  Tags).
  """

  alias Workshop.{Config, Docs}

  defp repo, do: Config.repo()
  defp query!(sql, params), do: repo().query!(sql, params)

  @now "(now() AT TIME ZONE 'UTC')"
  defp ms(col), do: "(extract(epoch from #{col}) * 1000)::bigint"

  @cols """
  d.id, d.base_id, d.version, d.superseded, d.slug, d.title, d.summary, d.body, d.tags,
  d.orientation, d.why, d.actor_kind, d.actor_role, d.actor_user::text,
  (SELECT u.name FROM users u WHERE u.id = d.actor_user),
  d.actor_agent, (SELECT u.name FROM users u WHERE u.id = d.actor_person),
  d.deleted_at IS NOT NULL, #{"(extract(epoch from d.inserted_at) * 1000)::bigint"},
  (SELECT c.version FROM workshop_docs c WHERE c.base_id = d.base_id AND NOT c.superseded),
  d.questions
  """

  defp row([
         id,
         base_id,
         version,
         superseded,
         slug,
         title,
         summary,
         body,
         tags,
         orientation,
         why,
         kind,
         role,
         user_id,
         user_name,
         agent_id,
         person_name,
         deleted,
         at_ms,
         latest,
         questions
       ]) do
    %{
      id: id,
      base_id: base_id,
      version: version,
      superseded: superseded,
      slug: slug,
      title: title,
      summary: summary,
      body: body,
      tags: tags || [],
      orientation: orientation,
      why: why,
      by: Map.put(by(kind, user_id, user_name, agent_id, person_name), :role, role),
      deleted: deleted,
      at_ms: at_ms,
      latest: latest,
      questions: questions || []
    }
  end

  defp by("user", id, name, _, _), do: %{kind: "user", id: id, name: name || "Someone"}
  defp by("deployer", _, _, _, _), do: %{kind: "deployer", id: nil, name: "The agent"}

  defp by("builder", _, _, agent_id, person),
    do: %{kind: "builder", id: agent_id, name: (person || "Someone") <> "'s agent"}

  defp by(_, _, _, _, _), do: %{kind: "library", id: nil, name: "The library"}

  defp rows(sql, params), do: query!(sql, params).rows |> Enum.map(&row/1)

  # ---------- The orientation ----------

  @doc """
  The orientation, made from the library's starter text the first time
  any door reads the docs (one current orientation: a second writer's
  insert is a no-op under the partial unique index).
  """
  def ensure_orientation do
    query!(
      "INSERT INTO workshop_docs (id, base_id, version, slug, title, body, orientation, why, actor_kind, inserted_at) " <>
        "SELECT nextval('workshop_docs_id_seq'), currval('workshop_docs_id_seq'), 1, $1, $2, $3, true, $4, 'library', #{@now} " <>
        "WHERE NOT EXISTS (SELECT 1 FROM workshop_docs WHERE orientation AND NOT superseded) " <>
        "ON CONFLICT DO NOTHING",
      [
        Docs.orientation_slug(),
        Docs.orientation_title(),
        Docs.orientation_body(),
        Docs.orientation_why()
      ]
    )

    :ok
  end

  # ---------- Reads ----------

  @doc "Current, undeleted docs' slugs and titles, newest first, at most `limit`."
  def titles(limit) do
    query!(
      "SELECT slug, title FROM workshop_docs WHERE NOT superseded AND deleted_at IS NULL " <>
        "ORDER BY inserted_at DESC LIMIT $1",
      [limit]
    ).rows
    |> Enum.map(fn [slug, title] -> %{slug: slug, title: title} end)
  end

  # A question matches when it holds every word of the search (`$6`, at
  # most eight, LIKE's wildcards escaped), in any case and order.
  @asks "(SELECT bool_and(qq ILIKE '%' || w || '%') FROM unnest($6::text[]) w)"

  @doc """
  Current, undeleted docs but the orientation, newest version first:
  matching `q` (`websearch_to_tsquery`) and carrying every tag of `tags`,
  older than the cursor `{at_ms, id}`, at most `limit`.
  """
  def list(q, tags, cursor, limit) do
    {before_ms, before_id} = cursor || {0, 0}

    rows(
      "SELECT #{@cols} FROM workshop_docs d WHERE NOT d.superseded AND d.deleted_at IS NULL " <>
        "AND NOT d.orientation " <>
        "AND ($1::text IS NULL OR d.search @@ websearch_to_tsquery('english', $1) " <>
        "OR EXISTS (SELECT 1 FROM unnest(d.questions) qq WHERE #{@asks})) " <>
        "AND d.tags @> $2::text[] " <>
        "AND ($3::bigint = 0 OR (#{ms("d.inserted_at")}, d.id) < ($3::bigint, $4::bigint)) " <>
        "ORDER BY d.inserted_at DESC, d.id DESC LIMIT $5",
      [q, tags, before_ms, before_id, limit, question_words(q)]
    )
  end

  @doc "The words a search matches questions by: lowercase, at most eight, LIKE-escaped."
  def question_words(nil), do: []

  def question_words(q) do
    q
    |> String.downcase()
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
    |> Enum.take(8)
    |> Enum.map(&String.replace(&1, ["\\", "%", "_"], fn c -> "\\" <> c end))
  end

  @doc """
  The docs whose questions match a search, each with the question it
  matched (the first, in the doc's order): current, undeleted docs, the
  orientation included, newest first, at most `limit`. ILIKE over every
  current doc's questions (at most 20 a doc): fine to some thousands of
  docs.
  """
  def answering(q, limit) do
    case question_words(q) do
      [] ->
        []

      words ->
        query!(
          "SELECT DISTINCT ON (d.id) d.slug, d.title, qq, d.inserted_at FROM workshop_docs d, " <>
            "unnest(d.questions) WITH ORDINALITY AS x(qq, n) " <>
            "WHERE NOT d.superseded AND d.deleted_at IS NULL AND #{String.replace(@asks, "$6", "$1")} " <>
            "ORDER BY d.id, n",
          [words]
        ).rows
        |> Enum.sort_by(fn [_, _, _, at] -> at end, {:desc, NaiveDateTime})
        |> Enum.take(limit)
        |> Enum.map(fn [slug, title, question, _] ->
          %{slug: slug, title: title, question: question}
        end)
    end
  end

  @doc """
  Current, undeleted docs (the orientation included) as a view shows them:
  carrying every tag of `tags`; edited within `edited_days` (nil: any
  time); in one column of a board (`{:tag, slug}`: carrying it; `{:none,
  scope}`: carrying no tag of that scope; nil: every doc); matching `q`;
  `sort` `"recent"` or `"title"`; `limit` from `offset`.
  """
  def view_list(%{} = o) do
    {where, params} = view_where(o)

    order =
      if o.sort == "title",
        do: "lower(d.title), d.id",
        else: "d.inserted_at DESC, d.id DESC"

    n = length(params)

    rows(
      "SELECT #{@cols} FROM workshop_docs d WHERE #{where} ORDER BY #{order} LIMIT $#{n + 1} OFFSET $#{n + 2}",
      params ++ [o.limit, o.offset]
    )
  end

  @doc "How many docs `view_list/1` would show in all (its `limit` and `offset` aside)."
  def view_count(%{} = o) do
    {where, params} = view_where(o)
    [[n]] = query!("SELECT count(*) FROM workshop_docs d WHERE #{where}", params).rows
    n
  end

  @doc """
  How many docs `view_list/1` would show in each column of a board grouped
  by `scope`, in one grouped query: `%{tag => n}`, `"none"` for docs with
  no tag of the scope (a doc carries at most one tag of a scope).
  """
  def view_counts(%{} = o, scope) do
    {where, params} = view_where(Map.put(o, :column, nil))

    query!(
      "SELECT coalesce(s.x, 'none'), count(*) FROM workshop_docs d " <>
        "LEFT JOIN LATERAL (SELECT x FROM unnest(d.tags) x WHERE x LIKE $5 || ':%' LIMIT 1) s ON true " <>
        "WHERE #{where} GROUP BY 1",
      params ++ [scope]
    ).rows
    |> Map.new(fn [tag, n] -> {tag, n} end)
  end

  defp view_where(o) do
    {column_sql, column_params} =
      case o[:column] do
        {:tag, slug} ->
          {"d.tags @> ARRAY[$4::text]", [slug]}

        {:none, scope} ->
          {"NOT EXISTS (SELECT 1 FROM unnest(d.tags) x WHERE x LIKE $4 || ':%')", [scope]}

        nil ->
          {"$4::text IS NULL", [nil]}
      end

    {"NOT d.superseded AND d.deleted_at IS NULL " <>
       "AND ($1::text IS NULL OR d.search @@ websearch_to_tsquery('english', $1)) " <>
       "AND d.tags @> $2::text[] " <>
       "AND ($3::int IS NULL OR d.inserted_at > #{@now} - make_interval(days => $3::int)) " <>
       "AND " <> column_sql, [o[:q], o.tags, o[:edited_days]] ++ column_params}
  end

  @doc "The orientation's current row (it is made first if need be)."
  def orientation do
    ensure_orientation()

    rows("SELECT #{@cols} FROM workshop_docs d WHERE d.orientation AND NOT d.superseded", [])
    |> List.first()
  end

  @doc "A doc's current row by its slug (deleted ones too), or nil."
  def current(slug) do
    rows("SELECT #{@cols} FROM workshop_docs d WHERE d.slug = $1 AND NOT d.superseded", [slug])
    |> List.first()
  end

  @doc "One version of the doc whose current slug is `slug`, or nil."
  def version(slug, n) do
    rows(
      "SELECT #{@cols} FROM workshop_docs d JOIN workshop_docs c ON c.base_id = d.base_id " <>
        "AND NOT c.superseded AND c.slug = $1 WHERE d.version = $2",
      [slug, n]
    )
    |> List.first()
  end

  @doc "A doc's versions, newest first, below `before` (0: from the newest), at most `limit`."
  def history(slug, before, limit) do
    rows(
      "SELECT #{@cols} FROM workshop_docs d JOIN workshop_docs c ON c.base_id = d.base_id " <>
        "AND NOT c.superseded AND c.slug = $1 " <>
        "WHERE ($2::int = 0 OR d.version < $2) ORDER BY d.version DESC LIMIT $3",
      [slug, before, limit]
    )
  end

  # ---------- Writes ----------

  defp actor_params({:user, user_id, role}), do: ["user", user_id, nil, nil, role]
  defp actor_params(:deployer), do: ["deployer", nil, nil, nil, nil]
  defp actor_params({:builder, agent_id, person}), do: ["builder", nil, agent_id, person, nil]

  # A writer's doc versions in the last day, counted inside the write's
  # transaction under a lock of that writer's, so parallel writes never
  # overshoot `cap` (`{:over_cap, cap}` past it).
  defp within_cap!(actor, cap) do
    {key, where, params} =
      case actor do
        {:user, user_id, _} ->
          {"user:" <> user_id, "actor_kind = 'user' AND actor_user = $1::text::uuid", [user_id]}

        :deployer ->
          {"deployer", "actor_kind = 'deployer' AND $1::int IS NULL", [nil]}

        {:builder, agent_id, _} ->
          {"builder:#{agent_id}", "actor_kind = 'builder' AND actor_agent = $1", [agent_id]}
      end

    query!("SELECT pg_advisory_xact_lock(hashtext('workshop_doc_writer:' || $1))", [key])

    [[n]] =
      query!(
        "SELECT count(*) FROM workshop_docs WHERE #{where} AND inserted_at > #{@now} - interval '1 day'",
        params
      ).rows

    if n >= cap, do: repo().rollback({:over_cap, cap})
  end

  # Tags change one at a time (an exclusive lock); a doc write holds the
  # same lock shared and checks its tags under it, so no version ever
  # wears a tag that is gone.
  @tags_lock 7_310_412
  defp tags_shared!, do: query!("SELECT pg_advisory_xact_lock_shared($1)", [@tags_lock])
  defp tags_exclusive!, do: query!("SELECT pg_advisory_xact_lock($1)", [@tags_lock])

  defp known_tags!(tags) do
    known =
      query!("SELECT slug FROM workshop_doc_tags WHERE slug = ANY($1::text[])", [tags]).rows
      |> List.flatten()

    case tags -- known do
      [] -> :ok
      gone -> repo().rollback({:unknown_tags, gone})
    end
  end

  defp insert!(fields, actor) do
    [kind, user, agent, person, role] = actor_params(actor)

    [[id]] =
      query!(
        "INSERT INTO workshop_docs (id, base_id, version, slug, title, summary, body, tags, orientation, " <>
          "why, actor_kind, actor_user, actor_agent, actor_person, deleted_at, inserted_at, actor_role, questions) VALUES " <>
          "(nextval('workshop_docs_id_seq'), coalesce($1::bigint, currval('workshop_docs_id_seq')), $2, $3, $4, $5, $6, " <>
          "$7::text[], $8, $9, $10, $11::text::uuid, $12, $13::text::uuid, " <>
          "CASE WHEN $14::boolean THEN #{@now} END, #{@now}, $15, $16::text[]) RETURNING id",
        [
          fields.base_id,
          fields.version,
          fields.slug,
          fields.title,
          fields.summary,
          fields.body,
          fields.tags,
          fields.orientation,
          fields.why,
          kind,
          user,
          agent,
          person,
          fields.deleted,
          role,
          Map.get(fields, :questions, [])
        ]
      ).rows

    id
  end

  defp by_id(id),
    do: rows("SELECT #{@cols} FROM workshop_docs d WHERE d.id = $1", [id]) |> List.first()

  @doc """
  A new doc: version 1 under a slug made from its title (a number added
  while one is taken). `{:ok, doc}`.
  """
  def create(%{title: title} = fields, actor, cap) do
    repo().transaction(fn ->
      within_cap!(actor, cap)
      tags_shared!()
      known_tags!(fields.tags)
      query!("SELECT pg_advisory_xact_lock($1)", [:erlang.phash2(:workshop_doc_slugs)])
      slug = free_slug(Docs.slug_of(title)) || repo().rollback(:slug_full)

      id =
        insert!(
          Map.merge(fields, %{
            base_id: nil,
            version: 1,
            slug: slug,
            orientation: false,
            deleted: false
          }),
          actor
        )

      by_id(id)
    end)
  end

  # The slug, or the first `<slug>-<n>` free (shortened so it stays 60
  # characters); nil when 2 to 10,000 are all taken.
  defp free_slug(slug) do
    # Every variant shares the slug's first 49 characters (a tail is at
    # most "-10000"); slugs hold no LIKE wildcard.
    taken =
      query!(
        "SELECT slug FROM workshop_docs WHERE NOT superseded AND slug LIKE $1 || '%'",
        [String.slice(slug, 0, 49)]
      ).rows
      |> List.flatten()
      |> MapSet.new()

    if MapSet.member?(taken, slug) do
      Enum.find_value(2..10_000, fn n ->
        candidate = suffixed(slug, n)
        if not MapSet.member?(taken, candidate), do: candidate
      end)
    else
      slug
    end
  end

  defp suffixed(slug, n) do
    tail = "-" <> Integer.to_string(n)
    String.slice(slug, 0, 60 - String.length(tail)) <> tail
  end

  # The current row of `slug`, locked for a new version.
  # One writer a doc at a time: a lock on the slug first, so a second
  # writer waits and then reads the version the first one made (a row lock
  # alone would leave it holding the superseded row, and nothing).
  defp lock(slug) do
    rows(
      "SELECT #{@cols} FROM workshop_docs d WHERE d.slug = $1 AND NOT d.superseded FOR UPDATE",
      [slug]
    )
    |> List.first()
  end

  @doc """
  The next version of a doc, made by `change` from its locked current row
  (`fn current -> {:ok, fields} | {:error, e} end`): checked against
  `base` when given (`{:changed, current_version}` otherwise). `{:ok,
  doc}` or `{:error, e}` (`:not_found`).
  """
  def next(slug, base, actor, cap, change) do
    repo().transaction(fn ->
      query!("SELECT pg_advisory_xact_lock(hashtext('workshop_doc:' || $1))", [slug])
      within_cap!(actor, cap)
      tags_shared!()
      current = lock(slug) || repo().rollback(:not_found)

      if base != nil and base != current.version,
        do: repo().rollback({:changed, current.version})

      case change.(current) do
        {:ok, fields} ->
          if Map.has_key?(fields, :tags), do: known_tags!(fields.tags)
          query!("UPDATE workshop_docs SET superseded = true WHERE id = $1", [current.id])

          id =
            insert!(
              %{
                base_id: current.base_id,
                version: current.version + 1,
                slug: current.slug,
                title: Map.get(fields, :title, current.title),
                summary: Map.get(fields, :summary, current.summary),
                body: Map.get(fields, :body, current.body),
                tags: Map.get(fields, :tags, current.tags),
                questions: Map.get(fields, :questions, current.questions),
                orientation: current.orientation,
                why: fields.why,
                deleted: Map.get(fields, :deleted, current.deleted)
              },
              actor
            )

          by_id(id)

        {:error, e} ->
          repo().rollback(e)
      end
    end)
  end

  # ---------- Tags ----------

  # How many current docs wear each tag: one pass over the current rows,
  # grouped (one tag's count uses the GIN index on tags).
  @counts "SELECT x AS slug, count(*) AS n FROM workshop_docs d, unnest(d.tags) x " <>
            "WHERE NOT d.superseded AND d.deleted_at IS NULL GROUP BY x"

  defp tag_row([slug, description, color, position, count]),
    do: %{slug: slug, description: description, color: color, position: position, count: count}

  # Tags in order: by scope, then within it by position (none last), then
  # by name.
  @tag_order "split_part(t.slug, ':', 1), t.position NULLS LAST, t.slug"

  @doc "Every tag, in order (by scope, position, name), with how many current docs carry it."
  def tags do
    query!(
      "SELECT t.slug, t.description, t.color, t.position, coalesce(c.n, 0) FROM workshop_doc_tags t " <>
        "LEFT JOIN (#{@counts}) c ON c.slug = t.slug ORDER BY #{@tag_order}",
      []
    ).rows
    |> Enum.map(&tag_row/1)
  end

  def tag(slug) do
    query!(
      "SELECT t.slug, t.description, t.color, t.position, (SELECT count(*) FROM workshop_docs d WHERE NOT d.superseded " <>
        "AND d.deleted_at IS NULL AND d.tags @> ARRAY[t.slug]) FROM workshop_doc_tags t WHERE t.slug = $1",
      [slug]
    ).rows
    |> Enum.map(&tag_row/1)
    |> List.first()
  end

  @doc "The tags there are, as a set of slugs."
  def tag_slugs do
    query!("SELECT slug FROM workshop_doc_tags", []).rows |> List.flatten() |> MapSet.new()
  end

  @doc "A new tag. `{:ok, tag}` or `{:error, :taken}`."
  def create_tag(slug, description, color, user_id, position \\ nil) do
    repo().transaction(fn ->
      tags_exclusive!()
      [[n]] = query!("SELECT count(*) FROM workshop_doc_tags", []).rows
      if n >= Docs.max_tag_count(), do: repo().rollback(:full)

      case query!(
             "INSERT INTO workshop_doc_tags (slug, description, color, created_by, position, inserted_at, updated_at) " <>
               "VALUES ($1, $2, $3, $4::text::uuid, $5, #{@now}, #{@now}) ON CONFLICT (slug) DO NOTHING RETURNING slug",
             [slug, description, color, user_id, position]
           ).rows do
        [[_]] -> tag(slug)
        [] -> repo().rollback(:taken)
      end
    end)
  end

  @doc """
  A tag changed: its description, colour and position, and maybe its slug. A new
  slug is written on every current doc that carries the old one (past
  versions keep the old); refused when the new slug is taken, or when a
  doc would then carry two tags of one scope. `{:ok, tag}` or `{:error, e}`.
  """
  def update_tag(slug, new_slug, description, color, position) do
    repo().transaction(fn ->
      tags_exclusive!()
      tag(slug) || repo().rollback(:not_found)

      if new_slug != slug do
        if tag(new_slug), do: repo().rollback(:taken)

        if clash?(slug, new_slug), do: repo().rollback(:scope_clash)

        query!(
          "UPDATE workshop_docs SET tags = array_replace(tags, $1, $2) WHERE NOT superseded AND $1 = ANY(tags)",
          [slug, new_slug]
        )
      end

      query!(
        "UPDATE workshop_doc_tags SET slug = $2, description = $3, color = $4, position = $5, updated_at = #{@now} WHERE slug = $1",
        [slug, new_slug, description, color, position]
      )

      tag(new_slug) || repo().rollback(:not_found)
    end)
  end

  # A current doc carrying `old` and another tag of `new`'s scope.
  defp clash?(old, new) do
    case Docs.scope(new) do
      nil ->
        false

      scope ->
        query!(
          "SELECT 1 FROM workshop_docs WHERE NOT superseded AND $1 = ANY(tags) AND EXISTS " <>
            "(SELECT 1 FROM unnest(tags) x WHERE x <> $1 AND x LIKE $2 || ':%') LIMIT 1",
          [old, scope]
        ).num_rows > 0
    end
  end

  @doc "A tag deleted: taken off every current doc (past versions keep it). `:ok` or `{:error, :not_found}`."
  def delete_tag(slug) do
    repo().transaction(fn ->
      tags_exclusive!()

      if query!("DELETE FROM workshop_doc_tags WHERE slug = $1", [slug]).num_rows == 0,
        do: repo().rollback(:not_found)

      query!(
        "UPDATE workshop_docs SET tags = array_remove(tags, $1) WHERE NOT superseded AND $1 = ANY(tags)",
        [slug]
      )

      :ok
    end)
    |> case do
      {:ok, :ok} -> :ok
      e -> e
    end
  end
end
