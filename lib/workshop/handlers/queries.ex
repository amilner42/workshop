defmodule Workshop.Handlers.Queries do
  @moduledoc """
  Saved queries' doors (docs/workshop.md, "Queries"), the same for people
  (any role-holder; anybody else the unknown answer) and both kinds of
  agent:

      GET  queries                       the list, by name
      GET  queries/:name?v=              a query, current or one version
      GET  queries/:name/history?before= its versions, newest first
      GET  queries/:name/docs            the docs whose charts name it
      POST queries                       a new query {name, description, sql, why}
      POST queries/:name                 a new version {base, why, description?, sql?}
      POST queries/:name/restore         {version, why}
      POST queries/:name/delete, /undelete {why}
      POST queries/:name/run             {fresh?}: its rows (`Workshop.Queries.Runs`)

  An agent's answer carrying a query's SQL or its rows has `note`. Writes
  are capped by the day as docs' are; runs a minute, and fresh runs (Run
  again) a minute, for every caller.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Docs, Queries, Rules}
  alias Workshop.Handlers.People
  alias Workshop.Queries.{Runs, Store}

  @max_int 2_147_483_647

  defdelegate person(reader), to: Workshop.Handlers.Docs
  defdelegate agent(agent), to: Workshop.Handlers.Docs

  defp actor({:person, user_id, role}), do: {:user, user_id, role}
  defp actor({:agent, %{kind: "builder", id: id, user_id: person}}), do: {:builder, id, person}
  defp actor({:agent, %{kind: "deployer"}}), do: :deployer

  defp key(who) do
    case actor(who) do
      {:user, id, _} -> "user:" <> id
      :deployer -> "deployer"
      {:builder, id, _} -> "builder:#{id}"
    end
  end

  defp note({:agent, _}), do: [{"note", Queries.note()}]
  defp note(_), do: []

  defp may_write({:person, user_id, _}), do: People.acting(user_id)
  defp may_write({:agent, _}), do: :ok

  defp cap({:person, _, _}), do: Docs.person_day()
  defp cap({:agent, %{kind: "builder"}}), do: Docs.builder_day()
  defp cap({:agent, _}), do: Docs.deployer_day()

  # ---------- Reads ----------

  def list_json(who) do
    with {:ok, who} <- who do
      {off, warnings} = status(who)

      {:ok,
       ok(
         note(who) ++
           [
             {"queries", Enum.map(Store.list(Queries.page()), &item_json/1)},
             {"off", off},
             {"warnings", warnings}
           ]
       )}
    end
  end

  # Whether queries may run on this database role (`Workshop.Queries.Guard`):
  # off for everyone (the reason and the pointer to the host's docs for
  # those who can act on it); the warnings for an owner and the deployer.
  defp status(who) do
    repo = Queries.repo()

    case Workshop.Queries.Guard.check(repo, fn sql, params -> repo.query(sql, params) end) do
      {:off, sentence} -> {off_sentence(who, sentence), []}
      {:ok, warnings} -> {nil, if(host_side?(who), do: warnings, else: [])}
    end
  rescue
    _ -> {nil, []}
  end

  # An owner and the deployer can act on the host's setup: they read why
  # queries are off and where to look; everyone else reads that they are.
  defp host_side?({:person, _, "owner"}), do: true
  defp host_side?({:agent, %{kind: "deployer"}}), do: true
  defp host_side?(_), do: false

  defp off_sentence(who, full),
    do: if(host_side?(who), do: full, else: "Queries are switched off for this app.")

  def get_json(who, name, v) do
    with {:ok, who} <- who,
         {:ok, query} <- find(name, v) do
      {:ok, ok(note(who) ++ [{"query", query_json(query)}])}
    end
  end

  defp find(name, v) when v in [nil, ""] do
    case Queries.name?(name) && Store.current(name) do
      %{} = q -> {:ok, q}
      _ -> {:error, Rules.not_found()}
    end
  end

  defp find(name, v) do
    with true <- Queries.name?(name),
         {:ok, n} when n <= @max_int <- Rules.parse_bounded(v),
         %{} = q <- Store.version(name, n) do
      {:ok, q}
    else
      _ -> {:error, Rules.not_found()}
    end
  end

  def history_json(who, name, before) do
    with {:ok, who} <- who,
         {:ok, current} <- find(name, nil) do
      before =
        case before && Rules.parse_bounded(before) do
          {:ok, n} when n <= @max_int -> n
          _ -> 0
        end

      page = Store.history(name, before, Queries.history_page() + 1)
      more? = length(page) > Queries.history_page()
      page = Enum.take(page, Queries.history_page())

      {:ok,
       ok(
         note(who) ++
           [
             {"query",
              object([
                {"name", current.name},
                {"latest", current.version},
                {"deleted", current.deleted}
              ])},
             {"versions", Enum.map(page, &query_json/1)},
             {"more", if(more?, do: List.last(page).version)}
           ]
       )}
    end
  end

  def docs_json(who, name) do
    with {:ok, who} <- who,
         {:ok, _} <- find(name, nil) do
      docs = Enum.map(Store.docs_using(name), &object([{"slug", &1.slug}, {"title", &1.title}]))
      {:ok, ok(note(who) ++ [{"docs", docs}])}
    end
  end

  # ---------- Writes ----------

  def create_json(who, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, name} <- valid(Queries.check_name(body["name"])),
         {:ok, description} <- valid(Queries.check_description(body["description"])),
         {:ok, sql} <- valid(Queries.check_sql(body["sql"])),
         {:ok, why} <- valid(Queries.check_why(body["why"])) do
      %{name: name, description: description, sql: sql, why: why}
      |> Store.create(actor(who), cap(who))
      |> written(who)
    end
  end

  def save_json(who, name, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, base} <- whole(body["base"], "Name the version you read (`base`)."),
         {:ok, why} <- valid(Queries.check_why(body["why"])),
         {:ok, fields} <- fields(body) do
      next(who, name, base, fn current ->
        if current.deleted,
          do: {:error, deleted_error()},
          else: {:ok, Map.put(fields, :why, why)}
      end)
    end
  end

  defp fields(body) do
    Enum.reduce_while(
      [
        {"description", :description, &Queries.check_description/1},
        {"sql", :sql, &Queries.check_sql/1}
      ],
      {:ok, %{}},
      fn {k, field, check}, {:ok, acc} ->
        if Map.has_key?(body, k) do
          case check.(body[k]) do
            {:ok, v} -> {:cont, {:ok, Map.put(acc, field, v)}}
            {:error, s} -> {:halt, {:error, invalid(s)}}
          end
        else
          {:cont, {:ok, acc}}
        end
      end
    )
  end

  def restore_json(who, name, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, why} <- valid(Queries.check_why(body["why"])),
         {:ok, n} <- whole(body["version"], "Name the version to restore."),
         %{} = old <-
           (Queries.name?(name) && Store.version(name, n)) || {:error, Rules.not_found()} do
      next(who, name, nil, fn current ->
        if old.version == current.version,
          do: {:error, invalid("That is the current version already.")},
          else: {:ok, %{description: old.description, sql: old.sql, deleted: false, why: why}}
      end)
    end
  end

  def delete_json(who, name, body, deleted?) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, why} <- valid(Queries.check_why(body["why"])) do
      next(who, name, nil, fn current ->
        if current.deleted == deleted?,
          do:
            {:error,
             {:conflict, "unchanged",
              if(deleted?,
                do: "That query is deleted already.",
                else: "That query is not deleted."
              )}},
          else: {:ok, %{deleted: deleted?, why: why}}
      end)
    end
  end

  defp next(who, name, base, change) do
    with true <- Queries.name?(name) || {:error, Rules.not_found()} do
      case Store.next(name, base, actor(who), cap(who), change) do
        {:ok, q} ->
          written({:ok, q}, who)

        {:error, :not_found} ->
          {:error, Rules.not_found()}

        {:error, {:changed, current}} ->
          {:error,
           {:conflict, "changed",
            "This query changed since version #{base}: it is at version #{current} now. Read it again.",
            [{"current", current}]}}

        {:error, e} ->
          {:error, write_error(e)}
      end
    end
  end

  defp written({:ok, q}, who), do: {:ok, ok(note(who) ++ [{"query", query_json(q)}])}
  defp written({:error, e}, _), do: {:error, write_error(e)}

  defp write_error(:taken), do: {:conflict, "taken", "A query has that name already."}

  defp write_error({:over_cap, cap}),
    do:
      {:limited, "docs_budget",
       "#{cap} query versions a day for each writer. Try again tomorrow.", 3600}

  defp write_error(e), do: e

  defp deleted_error, do: {:conflict, "deleted", "That query is deleted: undelete it first."}

  defp whole(n, _) when is_integer(n) and n > 0 and n <= @max_int, do: {:ok, n}

  defp whole(raw, sentence) when is_binary(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, n} when n > 0 and n <= @max_int -> {:ok, n}
      _ -> {:error, invalid(sentence)}
    end
  end

  defp whole(_, sentence), do: {:error, invalid(sentence)}

  defp valid({:ok, v}), do: {:ok, v}
  defp valid({:error, s}), do: {:error, invalid(s)}

  # ---------- Running ----------

  @doc """
  `POST queries/:name/run {fresh?}`: `{run: {columns, rows, truncated,
  ms, at_ms}}`, or `{run: {error, at_ms}}` for a query that failed (a
  200: the failure is the query's, and is shown where its chart is). A
  deleted query answers 409 `deleted`; a full node 429 `queries_busy`.
  """
  def run_json(who, name, body) do
    fresh? = is_map(body) and body["fresh"] == true

    with {:ok, who} <- who,
         :ok <- may_run(who, fresh?),
         {:ok, q} <- find(name, nil),
         :ok <-
           if(q.deleted,
             do: {:error, {:conflict, "deleted", "That query is deleted."}},
             else: :ok
           ) do
      case Runs.run({q.base_id, q.version}, q.sql, fresh?, key(who)) do
        {:ok, result, at} ->
          {:ok, ok(note(who) ++ [{"run", result_json(q, result, at)}])}

        {:error, sentence, at} ->
          {:ok,
           ok(
             note(who) ++
               [
                 {"run",
                  object([
                    {"name", q.name},
                    {"version", q.version},
                    {"error", sentence},
                    {"at_ms", at}
                  ])}
               ]
           )}

        :busy ->
          {:error,
           {:limited, "queries_busy", "Other queries are running. Try again in a moment.", 2}}

        :limited ->
          {:error,
           {:limited, "queries_limited",
            "You have run a lot of queries this minute. Try again in a minute.", 60}}

        {:off, sentence} ->
          {:error, {:conflict, "queries_off", off_sentence(who, sentence)}}
      end
    end
  end

  defp may_run(who, fresh?) do
    # Runs and running time are counted where a run really runs
    # (`Workshop.Queries.Runs`); here only the presses of Run again.
    buckets =
      if(fresh?,
        do: [{"workshop_query_fresh:" <> key(who) <> ":minute", Queries.fresh_per_minute(), 60}],
        else: []
      )

    case Workshop.Limiter.allow(buckets) do
      :ok ->
        :ok

      _refused ->
        {:error,
         {:limited, "queries_limited", "Too many runs for now. Try again in a minute.", 60}}
    end
  end

  defp result_json(q, result, at) do
    object([
      {"name", q.name},
      {"version", q.version},
      {"columns", result.columns},
      {"rows", result.rows},
      {"truncated", result.truncated},
      {"ms", result.ms},
      {"at_ms", at}
    ])
  end

  # ---------- JSON ----------

  defp by_json(by),
    do:
      object([{"kind", by.kind}, {"id", by.id}, {"name", by.name}, {"role_at_write", by[:role]}])

  defp query_json(q) do
    object([
      {"name", q.name},
      {"description", q.description},
      {"sql", q.sql},
      {"version", q.version},
      {"latest", q.latest},
      {"deleted", q.deleted},
      {"why", q.why},
      {"by", by_json(q.by)},
      {"at_ms", q.at_ms}
    ])
  end

  defp item_json(q) do
    object([
      {"name", q.name},
      {"description", q.description},
      {"version", q.version},
      {"deleted", q.deleted},
      {"docs", q.docs},
      {"by", by_json(q.by)},
      {"at_ms", q.at_ms}
    ])
  end
end
