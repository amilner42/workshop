defmodule Workshop.Queries.Store do
  @moduledoc """
  Saved queries' IO (docs/workshop.md, "Queries"): the rows of
  `workshop_queries`, every version of every query, kept as docs keep
  theirs (`Workshop.Docs.Store`): a save locks the query's name, counts
  the writer's day inside the write, supersedes the current row and
  inserts the next version.
  """

  alias Workshop.Config

  defp repo, do: Config.repo()
  defp query!(sql, params), do: repo().query!(sql, params)

  @now "(now() AT TIME ZONE 'UTC')"

  @cols """
  q.id, q.base_id, q.version, q.name, q.description, q.sql, q.why, q.actor_kind, q.actor_role,
  q.actor_user::text, (SELECT u.name FROM users u WHERE u.id = q.actor_user),
  q.actor_agent, (SELECT u.name FROM users u WHERE u.id = q.actor_person),
  q.deleted_at IS NOT NULL, (extract(epoch from q.inserted_at) * 1000)::bigint,
  (SELECT c.version FROM workshop_queries c WHERE c.base_id = q.base_id AND NOT c.superseded)
  """

  defp row([
         id,
         base,
         version,
         name,
         description,
         sql,
         why,
         kind,
         role,
         user,
         user_name,
         agent,
         person,
         deleted,
         at,
         latest
       ]) do
    %{
      id: id,
      base_id: base,
      version: version,
      name: name,
      description: description,
      sql: sql,
      why: why,
      by: Map.put(by(kind, user, user_name, agent, person), :role, role),
      deleted: deleted,
      at_ms: at,
      latest: latest
    }
  end

  defp by("user", id, name, _, _), do: %{kind: "user", id: id, name: name || "Someone"}
  defp by("deployer", _, _, _, _), do: %{kind: "deployer", id: nil, name: "The agent"}

  defp by("builder", _, _, agent, person),
    do: %{kind: "builder", id: agent, name: (person || "Someone") <> "'s agent"}

  defp rows(sql, params), do: query!(sql, params).rows |> Enum.map(&row/1)

  # A doc names a query when a line of its body reads `query: <name>`
  # (the chart block's own line; docs/workshop.md, "Charts").
  @uses "d.body ~ ('(^|\\n)[ \\t]*query:[ \\t]*' || q.name || '[ \\t]*(\\n|$)')"

  @doc "Current queries (deleted ones too, marked), by name, with how many current docs use each."
  def list(limit) do
    query!(
      "SELECT #{@cols}, (SELECT count(*) FROM workshop_docs d WHERE NOT d.superseded " <>
        "AND d.deleted_at IS NULL AND #{@uses}) FROM workshop_queries q WHERE NOT q.superseded " <>
        "ORDER BY q.name LIMIT $1",
      [limit]
    ).rows
    |> Enum.map(fn r -> r |> Enum.drop(-1) |> row() |> Map.put(:docs, List.last(r)) end)
  end

  def current(name),
    do:
      rows("SELECT #{@cols} FROM workshop_queries q WHERE q.name = $1 AND NOT q.superseded", [
        name
      ])
      |> List.first()

  def version(name, n) do
    rows(
      "SELECT #{@cols} FROM workshop_queries q JOIN workshop_queries c ON c.base_id = q.base_id " <>
        "AND NOT c.superseded AND c.name = $1 WHERE q.version = $2",
      [name, n]
    )
    |> List.first()
  end

  def history(name, before, limit) do
    rows(
      "SELECT #{@cols} FROM workshop_queries q JOIN workshop_queries c ON c.base_id = q.base_id " <>
        "AND NOT c.superseded AND c.name = $1 WHERE ($2::int = 0 OR q.version < $2) " <>
        "ORDER BY q.version DESC LIMIT $3",
      [name, before, limit]
    )
  end

  @doc "The current, undeleted docs whose chart blocks name this query: `[%{slug, title}]`."
  def docs_using(name) do
    query!(
      "SELECT d.slug, d.title FROM workshop_docs d, (SELECT $1::text AS name) q " <>
        "WHERE NOT d.superseded AND d.deleted_at IS NULL AND #{@uses} ORDER BY d.title LIMIT 100",
      [name]
    ).rows
    |> Enum.map(fn [slug, title] -> %{slug: slug, title: title} end)
  end

  # ---------- Writes ----------

  defp actor_params({:user, id, role}), do: ["user", id, nil, nil, role]
  defp actor_params(:deployer), do: ["deployer", nil, nil, nil, nil]
  defp actor_params({:builder, agent, person}), do: ["builder", nil, agent, person, nil]

  defp within_cap!(actor, cap) do
    {key, where, params} =
      case actor do
        {:user, id, _} ->
          {"user:" <> id, "actor_kind = 'user' AND actor_user = $1::text::uuid", [id]}

        :deployer ->
          {"deployer", "actor_kind = 'deployer' AND $1::int IS NULL", [nil]}

        {:builder, agent, _} ->
          {"builder:#{agent}", "actor_kind = 'builder' AND actor_agent = $1", [agent]}
      end

    query!("SELECT pg_advisory_xact_lock(hashtext('workshop_query_writer:' || $1))", [key])

    [[n]] =
      query!(
        "SELECT count(*) FROM workshop_queries WHERE #{where} AND inserted_at > #{@now} - interval '1 day'",
        params
      ).rows

    if n >= cap, do: repo().rollback({:over_cap, cap})
  end

  defp insert!(f, actor) do
    [kind, user, agent, person, role] = actor_params(actor)

    [[id]] =
      query!(
        "INSERT INTO workshop_queries (id, base_id, version, name, description, sql, why, actor_kind, " <>
          "actor_user, actor_agent, actor_person, actor_role, deleted_at, inserted_at) VALUES " <>
          "(nextval('workshop_queries_id_seq'), coalesce($1::bigint, currval('workshop_queries_id_seq')), " <>
          "$2, $3, $4, $5, $6, $7, $8::text::uuid, $9, $10::text::uuid, $11, " <>
          "CASE WHEN $12::boolean THEN #{@now} END, #{@now}) RETURNING id",
        [
          f.base_id,
          f.version,
          f.name,
          f.description,
          f.sql,
          f.why,
          kind,
          user,
          agent,
          person,
          role,
          f.deleted
        ]
      ).rows

    rows("SELECT #{@cols} FROM workshop_queries q WHERE q.id = $1", [id]) |> List.first()
  end

  defp lock_name!(name),
    do: query!("SELECT pg_advisory_xact_lock(hashtext('workshop_query:' || $1))", [name])

  @doc "Version 1 of a new query. `{:ok, query}`, or `{:error, :taken | {:over_cap, n}}`."
  def create(fields, actor, cap) do
    repo().transaction(fn ->
      lock_name!(fields.name)
      within_cap!(actor, cap)
      if current(fields.name), do: repo().rollback(:taken)

      insert!(Map.merge(fields, %{base_id: nil, version: 1, deleted: false}), actor)
    end)
  end

  @doc """
  The next version of `name`, made by `change` from its current row
  (`fn current -> {:ok, fields} | {:error, e} end`), checked against
  `base` when given (`{:changed, current_version}` otherwise).
  """
  def next(name, base, actor, cap, change) do
    repo().transaction(fn ->
      lock_name!(name)
      within_cap!(actor, cap)

      current =
        rows(
          "SELECT #{@cols} FROM workshop_queries q WHERE q.name = $1 AND NOT q.superseded FOR UPDATE",
          [name]
        )
        |> List.first() || repo().rollback(:not_found)

      if base != nil and base != current.version, do: repo().rollback({:changed, current.version})

      case change.(current) do
        {:ok, fields} ->
          query!("UPDATE workshop_queries SET superseded = true WHERE id = $1", [current.id])

          insert!(
            %{
              base_id: current.base_id,
              version: current.version + 1,
              name: current.name,
              description: Map.get(fields, :description, current.description),
              sql: Map.get(fields, :sql, current.sql),
              why: fields.why,
              deleted: Map.get(fields, :deleted, current.deleted)
            },
            actor
          )

        {:error, e} ->
          repo().rollback(e)
      end
    end)
  end
end
