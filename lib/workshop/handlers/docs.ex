defmodule Workshop.Handlers.Docs do
  @moduledoc """
  Docs' doors (docs/workshop.md, "Docs"), the same for people and agents:
  people under `path` (any role-holder; anybody else the unknown answer),
  agents under `<path>/agent` (both kinds). Every doc and tag write is
  open to all of them; each version records who made it and why.

      GET  docs?q=&tag=&before=          the list (the orientation first)
      GET  docs/:slug?v=                 a doc, current or one version
      GET  docs/:slug/history?before=    its versions, newest first
      POST docs                          a new doc
      POST docs/:slug                    a new version (the whole doc), from `base`
      POST docs/:slug/edit               a new version by exact-text edits, from `base`
      POST docs/:slug/restore            a new version with an old one's words
      POST docs/:slug/delete, /undelete  a new version, deleted or not
      GET  doc-tags; POST doc-tags; POST doc-tags/:slug; POST doc-tags/:slug/delete
      GET  orientation                   (agents) the orientation

  An agent's answer carrying a doc's words has `note`
  (`Workshop.Docs.note/0`). Nothing rings a bell for a doc; a write is
  said on the lobby (`{kind: "doc", slug, version}`) so an open page can
  say a newer version exists.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Docs, Rules}
  alias Workshop.Docs.Store
  alias Workshop.Handlers.People

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  # A version is a Postgres integer: anything above 2^31 - 1 is no version.
  @max_int 2_147_483_647

  # ---------- Who is asking ----------

  @doc "A person: a role-holder (`{:person, user_id, role}`), else the unknown answer."
  def person(reader) do
    case Rules.enter(reader) do
      {:ok, {user_id, role}} -> {:ok, {:person, user_id, role}}
      e -> e
    end
  end

  @doc "An agent, as the agent door admitted it."
  def agent(agent), do: {:ok, {:agent, agent}}

  # Every shape named: an agent of any other kind fails closed (no clause).
  defp actor({:person, user_id, role}), do: {:user, user_id, role}
  defp actor({:agent, %{kind: "builder", id: id, user_id: person}}), do: {:builder, id, person}
  defp actor({:agent, %{kind: "deployer"}}), do: :deployer

  defp note({:agent, _}), do: [{"note", Docs.note()}]
  defp note(_), do: []

  # A write's limits: a person's minute of acts before it; every writer's
  # day of doc versions inside the write (`cap/1`, counted in Postgres).
  defp may_write({:person, user_id, _}), do: People.acting(user_id)
  defp may_write({:agent, _}), do: :ok

  defp cap({:person, _, _}), do: Docs.person_day()
  defp cap({:agent, %{kind: "builder"}}), do: Docs.builder_day()
  defp cap({:agent, _}), do: Docs.deployer_day()

  # A tag write: a minute's budget for each writer, people and agents.
  defp may_tag(who) do
    key =
      case actor(who) do
        {:user, id, _} -> "user:" <> id
        :deployer -> "deployer"
        {:builder, id, _} -> "builder:#{id}"
      end

    People.tagging(key)
  end

  defp written({:ok, doc}, who) do
    said(doc)
    {:ok, ok(note(who) ++ [{"doc", doc_json(doc)}])}
  end

  defp written({:error, e}, _who), do: {:error, write_error(e)}

  defp write_error({:over_cap, cap}),
    do:
      {:limited, "docs_budget", "#{cap} doc versions a day for each writer. Try again tomorrow.",
       3600}

  defp write_error({:unknown_tags, gone}),
    do: invalid("No tag is named #{Enum.join(gone, ", ")} now: make it under Tags first.")

  defp write_error(:slug_full),
    do: {:conflict, "slug_taken", "Too many docs share that title: choose another."}

  defp write_error(e), do: e

  # ---------- Reads ----------

  @doc "`GET docs?q=&tag=&before=`: `{docs, more}`; the orientation first on the first page."
  def list_json(who, params) do
    if params["view"] not in [nil, ""],
      do: view_list_json(who, params),
      else: plain_list_json(who, params)
  end

  defp plain_list_json(who, params) do
    with {:ok, who} <- who,
         {:ok, q} <- query(params["q"]),
         {:ok, tags} <- tag_filter(params["tag"]),
         {:ok, cursor} <- cursor(params["before"]) do
      if q,
        do: with(:ok <- may_search(who), do: search_json(who, q, tags, cursor, prefix?(params))),
        else: browse_json(who, tags, cursor)
    end
  end

  # A search (docs/workshop.md, "Searching the docs"): its best docs in
  # one page (`more` is null; a cursor past it finds nothing), each with
  # where it matched, its matched questions and snippets; `answers` (the
  # docs whose questions match, each with its best question) kept for
  # clients before 0.14.2; `matched` says whether every word or any word.
  defp search_json(who, q, tags, cursor, prefix?) do
    case Workshop.Docs.Search.run(q, tags, prefix: prefix?) do
      {:ok, %{matched: matched, results: results}} ->
        results = if cursor, do: [], else: results

        answers =
          results
          |> Enum.filter(&(&1.matched_questions != []))
          |> Enum.take(5)
          |> Enum.map(fn r ->
            object([
              {"slug", r.slug},
              {"title", r.title},
              {"question", r.matched_questions |> hd() |> Workshop.Docs.Search.plain()}
            ])
          end)

        {:ok,
         ok(
           note(who) ++
             [
               {"docs", Enum.map(results, &found_json/1)},
               {"more", nil},
               {"answers", answers},
               {"matched", matched}
             ]
         )}

      {:error, e} ->
        {:error, search_error(e)}
    end
  end

  # A caller's minute of searches (people and both kinds of agent): the
  # page's box waits for a pause in the typing before it asks.
  defp may_search(who) do
    key =
      case actor(who) do
        {:user, id, _} -> "user:" <> id
        :deployer -> "deployer"
        {:builder, id, _} -> "builder:#{id}"
      end

    case Workshop.Limiter.allow([
           {"workshop_doc_search:" <> key <> ":minute", Workshop.Docs.Search.per_minute(), 60}
         ]) do
      :ok ->
        :ok

      {:refused, _key, retry_after_s} ->
        {:error,
         {:limited, "search_limited",
          "#{Workshop.Docs.Search.per_minute()} searches a minute: wait a moment and search again.",
          max(retry_after_s, 1)}}
    end
  end

  defp search_error(:slow), do: slow()

  defp search_error(:busy),
    do: {:limited, "search_busy", "Too many searches are running: try again in a moment.", 1}

  # A view's or a board's statements with a search: bounded as a search
  # is (a slot, one transaction, the statement timeout, one budget for
  # them all); without one, as before.
  defp searching(nil, fun), do: {:ok, fun.(fn -> :ok end)}

  defp searching(_q, fun) do
    deadline = Workshop.Docs.Search.deadline()

    Workshop.Docs.Search.bounded(fn ->
      fun.(fn -> Workshop.Docs.Search.deadline!(deadline) end)
    end)
  end

  # The page's as-you-type box asks `prefix=1`: its last word, while no
  # space follows it, is matched as a prefix too.
  defp prefix?(%{"prefix" => p, "q" => q}) when p in ["1", "true"] and is_binary(q),
    do: not String.match?(q, ~r/\s$/u)

  defp prefix?(_), do: false

  defp slow,
    do: {:limited, "search_slow", "That search took too long: try fewer or plainer words.", 2}

  defp found_json(r) do
    %Jason.OrderedObject{values: values} = item_json(r)

    object(
      values ++
        [
          {"matched_in", r.matched_in},
          {"matched_questions",
           Enum.map(r.matched_questions, fn p ->
             object([{"text", Workshop.Docs.Search.plain(p)}, {"parts", p}])
           end)},
          {"snippets",
           Enum.map(r.snippets, fn s ->
             object([
               {"heading", s.heading},
               {"text", Workshop.Docs.Search.plain(s.parts)},
               {"parts", s.parts}
             ])
           end)}
        ]
    )
  end

  @doc """
  `GET doc-questions?q=&offset=` (docs/workshop.md, "Searching the
  docs"): with `q`, the questions alone that match it, best first, at
  most 20: `{questions: [{question, parts, slug, title}], matched}`;
  without, every question by doc, by title, 50 docs a page: `{docs:
  [{slug, title, questions}], more}` (`more` the next `offset`).
  """
  def question_search_json(who, params) do
    with {:ok, who} <- who,
         {:ok, q} <- query(params["q"]),
         {:ok, offset} <- offset(params["offset"]) do
      if q do
        with :ok <- may_search(who) do
          question_search(who, q, params)
        end
      else
        page = Workshop.Docs.Search.question_list(offset)

        {:ok,
         ok(
           note(who) ++
             [
               {"docs",
                Enum.map(page.docs, fn d ->
                  object([{"slug", d.slug}, {"title", d.title}, {"questions", d.questions}])
                end)},
               {"more", if(page.more, do: Integer.to_string(page.more))}
             ]
         )}
      end
    end
  end

  defp question_search(who, q, params) do
    case Workshop.Docs.Search.questions(q, prefix: prefix?(params)) do
      {:ok, %{matched: matched, questions: qs}} ->
        {:ok,
         ok(
           note(who) ++
             [
               {"questions",
                Enum.map(qs, fn x ->
                  object([
                    {"question", x.question},
                    {"parts", x.parts},
                    {"slug", x.slug},
                    {"title", x.title}
                  ])
                end)},
               {"matched", matched}
             ]
         )}

      {:error, e} ->
        {:error, search_error(e)}
    end
  end

  # The list without a search: newest first, the orientation pinned
  # first on the first page of an unfiltered list.
  defp browse_json(who, tags, cursor) do
    Store.ensure_orientation()
    page = Store.list(nil, tags, cursor, Docs.page() + 1)
    more? = length(page) > Docs.page()
    page = Enum.take(page, Docs.page())

    first =
      if cursor == nil and tags == [],
        do: List.wrap(Store.orientation()),
        else: []

    {:ok,
     ok(
       note(who) ++
         [
           {"docs", Enum.map(first ++ page, &item_json/1)},
           {"more", if(more?, do: cursor_of(List.last(page)))},
           {"answers", []}
         ]
     )}
  end

  # ---------- Views ----------

  @board_page 20
  # At most this many tag columns on a board (and then "none").
  @board_columns 50

  # `GET docs?view=&column=&offset=&q=&tag=`: the docs a saved view shows,
  # its order, paged by offset; `column` (a tag of its scope, or `none`)
  # narrows to one column of its board. `{docs, more, count}`.
  defp view_list_json(who, params) do
    with {:ok, who} <- who,
         {:ok, view} <- find_view(params["view"]),
         {:ok, q} <- query(params["q"]),
         {:ok, tags} <- tag_filter(params["tag"]),
         {:ok, column} <- column(view, params["column"]),
         {:ok, offset} <- offset(params["offset"]),
         :ok <- if(q, do: may_search(who), else: :ok) do
      o = %{
        q: q,
        tags: Enum.uniq(view.tags ++ tags),
        edited_days: view.edited_days,
        sort: view.sort,
        column: column
      }

      read =
        searching(q, fn _deadline! ->
          {Store.view_list(Map.merge(o, %{limit: Docs.page() + 1, offset: offset})),
           Store.view_count(o)}
        end)

      case read do
        {:ok, {page, count}} ->
          {:ok,
           ok(
             note(who) ++
               [
                 {"docs", page |> Enum.take(Docs.page()) |> Enum.map(&item_json/1)},
                 {"more",
                  if(length(page) > Docs.page(), do: Integer.to_string(offset + Docs.page()))},
                 {"count", count}
               ]
           )}

        {:error, e} ->
          {:error, search_error(e)}
      end
    end
  end

  defp find_view(slug) do
    case Workshop.Docs.Views.slug?(slug) && Workshop.Docs.Views.get(slug) do
      %{} = v -> {:ok, v}
      _ -> {:error, Rules.not_found()}
    end
  end

  defp column(_view, nil), do: {:ok, nil}
  defp column(_view, ""), do: {:ok, nil}

  defp column(%{group_by: nil}, _),
    do: {:error, invalid("This view groups by nothing: it has no columns.")}

  defp column(%{group_by: scope}, "none"), do: {:ok, {:none, scope}}

  defp column(%{group_by: scope}, tag) do
    if is_binary(tag) and Docs.scope(tag) == scope and Docs.tag?(tag),
      do: {:ok, {:tag, tag}},
      else: {:error, invalid("A column is a tag of #{scope}, or none.")}
  end

  defp offset(nil), do: {:ok, 0}
  defp offset(""), do: {:ok, 0}

  defp offset(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, n} when n <= 10_000 -> {:ok, n}
      _ -> {:error, invalid("That is not an offset.")}
    end
  end

  @doc """
  `GET docs/board?view=&q=&tag=`: a view's board: a column a tag of its
  scope (the tags' order) and a trailing `none`, each `{tag, description,
  color, count, docs, more}` with its first 20 docs; a column pages on
  its own (`GET docs?view=&column=&offset=`).
  """
  def board_json(who, params) do
    with {:ok, who} <- who,
         {:ok, view} <- find_view(params["view"]),
         {:ok, q} <- query(params["q"]),
         {:ok, tags} <- tag_filter(params["tag"]),
         :ok <-
           if(view.group_by,
             do: :ok,
             else: {:error, invalid("This view groups by nothing: it has no board.")}
           ),
         :ok <- if(q, do: may_search(who), else: :ok) do
      base = %{
        q: q,
        tags: Enum.uniq(view.tags ++ tags),
        edited_days: view.edited_days,
        sort: view.sort
      }

      scoped =
        Store.tags()
        |> Enum.filter(&(Docs.scope(&1.slug) == view.group_by))

      # A board's columns are capped: a list query each, and one grouped
      # count for them all.
      shown = Enum.take(scoped, @board_columns)

      columns =
        Enum.map(shown, fn t -> {t.slug, t.description, t.color, {:tag, t.slug}} end) ++
          [{"none", "No #{view.group_by} tag", "grey", {:none, view.group_by}}]

      read =
        searching(q, fn deadline! ->
          counts = Store.view_counts(base, view.group_by)

          pages =
            Enum.map(columns, fn {_, _, _, column} ->
              deadline!.()

              Store.view_list(
                Map.merge(base, %{column: column, limit: @board_page + 1, offset: 0})
              )
            end)

          {counts, pages}
        end)

      with {:ok, {counts, pages}} <- read_or_error(read) do
        board(who, view, scoped, columns, counts, pages)
      end
    end
  end

  defp read_or_error({:ok, v}), do: {:ok, v}
  defp read_or_error({:error, e}), do: {:error, search_error(e)}

  defp board(who, view, scoped, columns, counts, pages) do
    json =
      Enum.zip(columns, pages)
      |> Enum.map(fn {{slug, description, color, _column}, page} ->
        object([
          {"tag", slug},
          {"description", description},
          {"color", color},
          {"count", Map.get(counts, slug, 0)},
          {"docs", page |> Enum.take(@board_page) |> Enum.map(&item_json/1)},
          {"more", if(length(page) > @board_page, do: Integer.to_string(@board_page))}
        ])
      end)

    {:ok,
     ok(
       note(who) ++
         [{"view", view_json(view)}, {"columns", json}, {"tags_in_scope", length(scoped)}]
     )}
  end

  @doc "`GET doc-views`: `{views}`, in the order they were made."
  def views_json(who) do
    with {:ok, who} <- who do
      {:ok, ok(note(who) ++ [{"views", Enum.map(Workshop.Docs.Views.all(), &view_json/1)}])}
    end
  end

  @doc "`POST doc-views {name, tags?, edited_days?, group_by?, sort?, layout?}`: a new view. `{view}`."
  def create_view_json(who, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_tag(who),
         {:ok, f} <- valid(Workshop.Docs.Views.check(body, Store.tag_slugs())) do
      case Workshop.Docs.Views.create(f, actor(who)) do
        {:ok, v} ->
          {:ok, ok(note(who) ++ [{"view", view_json(v)}])}

        {:error, :full} ->
          {:error,
           {:conflict, "views_full",
            "#{Workshop.Docs.Views.max_views()} views at most: delete one first."}}
      end
    end
  end

  @doc "`POST doc-views/:slug {...}`: a view changed (a field left out keeps its value). `{view}`."
  def update_view_json(who, slug, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_tag(who),
         {:ok, view} <- find_view(slug),
         {:ok, f} <-
           valid(
             Workshop.Docs.Views.check(
               body,
               Store.tag_slugs() |> MapSet.union(MapSet.new(view.tags)),
               view
             )
           ) do
      case Workshop.Docs.Views.update(slug, f, actor(who)) do
        {:ok, v} -> {:ok, ok(note(who) ++ [{"view", view_json(v)}])}
        {:error, :not_found} -> {:error, Rules.not_found()}
      end
    end
  end

  @doc "`POST doc-views/:slug/delete`: the view gone (the docs stay). `{}`."
  def delete_view_json(who, slug) do
    with {:ok, who} <- who,
         :ok <- may_tag(who),
         true <- Workshop.Docs.Views.slug?(slug) || {:error, Rules.not_found()} do
      case Workshop.Docs.Views.delete(slug) do
        :ok -> {:ok, ok(note(who))}
        {:error, :not_found} -> {:error, Rules.not_found()}
      end
    end
  end

  defp view_json(v) do
    object([
      {"slug", v.slug},
      {"name", v.name},
      {"tags", v.tags},
      {"edited_days", v.edited_days},
      {"group_by", v.group_by},
      {"sort", v.sort},
      {"layout", v.layout},
      {"by", v.by},
      {"at_ms", v.at_ms}
    ])
  end

  defp query(nil), do: {:ok, nil}

  defp query(q) when is_binary(q) do
    case String.trim(q) do
      "" ->
        {:ok, nil}

      q ->
        if String.length(q) <= 200,
          do: {:ok, q},
          else: {:error, invalid("200 characters at most.")}
    end
  end

  defp query(_), do: {:error, invalid("That is not a search.")}

  defp tag_filter(nil), do: {:ok, []}
  defp tag_filter(""), do: {:ok, []}

  defp tag_filter(raw) when is_binary(raw) do
    tags = raw |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

    if Enum.all?(tags, &Docs.tag?/1) and length(tags) <= Docs.max_tags(),
      do: {:ok, tags},
      else: {:error, invalid("A tag filter is tag names, separated by commas.")}
  end

  defp tag_filter(_), do: {:error, invalid("A tag filter is tag names, separated by commas.")}

  defp cursor(nil), do: {:ok, nil}
  defp cursor(""), do: {:ok, nil}

  defp cursor(raw) when is_binary(raw) do
    with [a, b] <- String.split(raw, "_"),
         {:ok, ms} <- Rules.parse_bounded(a),
         {:ok, id} <- Rules.parse_bounded(b) do
      {:ok, {ms, id}}
    else
      _ -> {:error, invalid("That is not a cursor.")}
    end
  end

  defp cursor(_), do: {:error, invalid("That is not a cursor.")}

  defp cursor_of(doc), do: "#{doc.at_ms}_#{doc.id}"

  @doc """
  `GET docs/:slug?v=`: `{doc}`, the current version or the one asked
  (read-only). With `section=` (docs/workshop.md, "Searching the docs"):
  `{section: {slug, title, version, heading, level, text}}`, that section
  alone (its heading line and what is under it, subsections included).
  """
  def get_json(who, slug, v, section \\ nil)

  def get_json(who, slug, v, section) when section not in [nil, ""] do
    with {:ok, who} <- who,
         true <-
           (is_binary(section) and String.length(section) <= 200) ||
             {:error, invalid("A section is named by its heading, 200 characters at most.")},
         :ok <- Store.ensure_orientation(),
         {:ok, doc} <- find(slug, v) do
      case Workshop.Docs.Sections.find(doc.body, section) do
        {:ok, s} ->
          {:ok,
           ok(
             note(who) ++
               [
                 {"section",
                  object([
                    {"slug", doc.slug},
                    {"title", doc.title},
                    {"version", doc.version},
                    {"heading", s.heading},
                    {"level", s.level},
                    {"text", s.text}
                  ])}
               ]
           )}

        {:error, []} ->
          {:error, invalid("This doc has no headings: read it whole.")}

        {:error, headings} ->
          shown = headings |> Enum.uniq() |> Enum.take(40) |> Enum.join("; ")
          {:error, invalid("No one section of this doc is headed that. Its headings: " <> shown)}
      end
    end
  end

  def get_json(who, slug, v, _section) do
    with {:ok, who} <- who,
         :ok <- Store.ensure_orientation(),
         {:ok, doc} <- find(slug, v) do
      {:ok,
       ok(note(who) ++ [{"doc", doc_json(doc, mentions(who, doc, v) ++ body_links(who, doc))}])}
    end
  end

  # Where a doc is mentioned, on people's read of its current version
  # (docs/workshop.md, "Docs in the chat"): one indexed read.
  defp mentions({:person, _, _}, doc, v) when v in [nil, ""],
    do: [{"mentions", Enum.map(Workshop.Docs.Links.mentions(doc.slug), &mention_json/1)}]

  defp mentions(_, _, _), do: []

  defp mention_json(%{kind: "release"} = m),
    do: object([{"kind", "release"}, {"version", m.version}, {"at_ms", m.at_ms}])

  defp mention_json(m),
    do: object([{"kind", "thread"}, {"id", m.id}, {"title", m.title}, {"at_ms", m.at_ms}])

  @doc """
  `GET doc-links`: what a reference may name, for the composer's picker
  (docs/workshop.md, "Docs in the chat"): `{docs: [{slug, title}], views:
  [{slug, name}], queries: [{name, description}]}`, current and undeleted,
  docs newest first (at most 500).
  """
  def links_json(who) do
    with {:ok, who} <- who do
      Store.ensure_orientation()

      {:ok,
       ok(
         note(who) ++
           [
             {"docs",
              Enum.map(Store.titles(500), &object([{"slug", &1.slug}, {"title", &1.title}]))},
             {"views",
              Enum.map(
                Workshop.Docs.Views.all(),
                &object([{"slug", &1.slug}, {"name", &1.name}])
              )},
             {"queries",
              Enum.map(
                Workshop.Queries.Store.list(Workshop.Queries.page())
                |> Enum.reject(&Map.get(&1, :deleted, false)),
                &object([{"name", &1.name}, {"description", &1.description}])
              )}
           ]
       )}
    end
  end

  defp find(slug, v) when v in [nil, ""] do
    case Docs.slug?(slug) && Store.current(slug) do
      %{} = doc -> {:ok, doc}
      _ -> {:error, Rules.not_found()}
    end
  end

  defp find(slug, v) do
    with true <- Docs.slug?(slug),
         {:ok, n} when n <= @max_int <- Rules.parse_bounded(v),
         %{} = doc <- Store.version(slug, n) do
      {:ok, doc}
    else
      _ -> {:error, Rules.not_found()}
    end
  end

  @doc "`GET docs/:slug/history?before=`: `{doc: {slug, title, latest}, versions, more}`, newest first."
  def history_json(who, slug, before) do
    with {:ok, who} <- who,
         {:ok, current} <- find(slug, nil) do
      before =
        case before && Rules.parse_bounded(before) do
          {:ok, n} when n <= @max_int -> n
          _ -> 0
        end

      page = Store.history(slug, before, Docs.history_page() + 1)
      more? = length(page) > Docs.history_page()
      page = Enum.take(page, Docs.history_page())

      {:ok,
       ok(
         note(who) ++
           [
             {"doc",
              object([
                {"slug", current.slug},
                {"title", current.title},
                {"latest", current.version},
                {"orientation", current.orientation},
                {"deleted", current.deleted}
              ])},
             {"versions", Enum.map(page, &version_json/1)},
             {"more", if(more?, do: List.last(page).version)}
           ]
       )}
    end
  end

  @doc "`GET orientation` (agents): `{note, doc}`."
  def orientation_json(who) do
    with {:ok, who} <- who do
      {:ok, ok(note(who) ++ [{"doc", doc_json(Store.orientation())}])}
    end
  end

  # ---------- Writes ----------

  @doc "`POST docs {title, body, summary?, tags?, why}`: version 1 of a new doc. `{doc}`."
  def create_json(who, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, title} <- valid(Docs.check_title(body["title"])),
         {:ok, summary} <- valid(Docs.check_summary(body["summary"])),
         {:ok, text} <- valid(Docs.check_body(body["body"] || "")),
         {:ok, tags} <- valid(Docs.check_tags(body["tags"], Store.tag_slugs())),
         {:ok, questions} <- valid(Docs.check_questions(body["questions"] || [])),
         {:ok, why} <- valid(Docs.check_why(body["why"])),
         {:ok, thread} <- line_thread(who, body["thread"]) do
      Store.create(
        %{title: title, summary: summary, body: text, tags: tags, questions: questions, why: why},
        actor(who),
        cap(who)
      )
      |> lined(who, thread, "created")
      |> written(who)
    end
  end

  # ---------- A doc's change in a thread ----------

  # The thread an agent's doc write is recorded against (`thread`, the
  # same thread `send` may write in: the deployer any, a builder its own;
  # 403 otherwise, before anything is written), or nil. People choose no
  # thread: a person's own edits stay on the doc's page.
  defp line_thread(_who, nil), do: {:ok, nil}

  defp line_thread({:agent, agent}, raw) do
    with {:ok, id} <- thread_id(raw),
         %{} = thread <- @store.agent_thread(id) || {:error, Rules.not_found()},
         :ok <- Workshop.Handlers.Agent.owns(agent, thread) do
      {:ok, thread}
    end
  end

  defp line_thread(_person, _raw),
    do: {:error, invalid("Only an agent records a doc's change in a thread.")}

  defp thread_id(n) when is_integer(n) and n > 0, do: {:ok, n}

  defp thread_id(raw) when is_binary(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, n} when n > 0 -> {:ok, n}
      _ -> {:error, invalid("A thread is its id.")}
    end
  end

  defp thread_id(_), do: {:error, invalid("A thread is its id.")}

  # After a write, its quiet line in the thread (no bell, no unread, no
  # Telegram, nobody's `wait`): said on the thread's channel alone.
  defp lined({:ok, doc} = written, {:agent, agent}, %{} = thread, change) do
    by =
      case agent do
        %{kind: "builder", id: id} -> {"builder", id}
        _ -> {"deployer", nil}
      end

    event = Workshop.Docs.Links.record_event(thread.id, doc.slug, change, doc.why, by)
    @store.announce({:thread, thread.id, "doc_event", Workshop.Wire.doc_event_json(event)})
    written
  end

  defp lined(written, _who, _thread, _change), do: written

  defp change_of(fields) do
    cond do
      Map.get(fields, :deleted) == true -> "deleted"
      Map.keys(fields) -- [:why, :tags] == [] and Map.has_key?(fields, :tags) -> "retagged"
      true -> "updated"
    end
  end

  @doc """
  `POST docs/:slug {base, body, title?, summary?, tags?, why}`: the next
  version, the whole doc (a field left out keeps its value). 409 `changed`
  (with `current`) when `base` is not the latest version.
  """
  def save_json(who, slug, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, base} <- base(body["base"]),
         {:ok, why} <- valid(Docs.check_why(body["why"])),
         {:ok, fields} <- fields(body),
         {:ok, thread} <- line_thread(who, body["thread"]) do
      next(
        who,
        slug,
        base,
        fn current ->
          if current.deleted,
            do: {:error, deleted_error()},
            else: {:ok, Map.put(fields, :why, why)}
        end,
        {thread, change_of(fields)}
      )
    end
  end

  @doc """
  `POST docs/:slug/questions {add | remove, why, base?}`: the next version
  with a question added (at the end) or removed (docs/workshop.md,
  "Questions a doc answers"). `{doc}`.
  """
  def questions_json(who, slug, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, why} <- valid(Docs.check_why(body["why"])),
         {:ok, base} <- optional_base(body["base"]),
         {:ok, change} <- question_change(body),
         {:ok, thread} <- line_thread(who, body["thread"]) do
      next(
        who,
        slug,
        base,
        fn current ->
          questions =
            case change do
              {:add, q} -> current.questions ++ [q]
              {:remove, q} -> List.delete(current.questions, q)
            end

          cond do
            current.deleted ->
              {:error, deleted_error()}

            match?({:remove, _}, change) and questions == current.questions ->
              {:error, invalid("That doc does not list that question.")}

            true ->
              case Docs.check_questions(questions) do
                {:ok, ^questions} -> {:ok, %{questions: questions, why: why}}
                {:ok, _} -> {:error, invalid("That doc lists that question already.")}
                {:error, sentence} -> {:error, invalid(sentence)}
              end
          end
        end,
        {thread, "updated"}
      )
    end
  end

  defp optional_base(nil), do: {:ok, nil}
  defp optional_base(raw), do: base(raw)

  defp question_change(%{"add" => q}) do
    with {:ok, q} <- valid(Docs.check_question(q)), do: {:ok, {:add, q}}
  end

  defp question_change(%{"remove" => q}) when is_binary(q), do: {:ok, {:remove, String.trim(q)}}
  defp question_change(_), do: {:error, invalid("Name a question to `add` or to `remove`.")}

  defp fields(body) do
    known = Store.tag_slugs()

    Enum.reduce_while(
      [
        {"title", :title, &Docs.check_title/1},
        {"summary", :summary, &Docs.check_summary/1},
        {"body", :body, &Docs.check_body/1},
        {"tags", :tags, &Docs.check_tags(&1, known)},
        {"questions", :questions, &Docs.check_questions/1}
      ],
      {:ok, %{}},
      fn {key, field, check}, {:ok, acc} ->
        if Map.has_key?(body, key) do
          case check.(body[key]) do
            {:ok, value} -> {:cont, {:ok, Map.put(acc, field, value)}}
            {:error, sentence} -> {:halt, {:error, invalid(sentence)}}
          end
        else
          {:cont, {:ok, acc}}
        end
      end
    )
  end

  @doc """
  `POST docs/:slug/edit {base, why, edits: [{replace, with}]}`: the next
  version by exact-text edits on the body, in order, each matching
  exactly once (422 with the count otherwise).
  """
  def edit_json(who, slug, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, base} <- base(body["base"]),
         {:ok, why} <- valid(Docs.check_why(body["why"])),
         {:ok, edits} <- edits(body["edits"]),
         {:ok, thread} <- line_thread(who, body["thread"]) do
      next(
        who,
        slug,
        base,
        fn current ->
          cond do
            current.deleted ->
              {:error, deleted_error()}

            true ->
              with {:ok, text} <- Docs.apply_edits(current.body, edits),
                   {:ok, text} <- Docs.check_body(text) do
                {:ok, %{body: text, why: why}}
              else
                {:error, sentence} -> {:error, invalid(sentence)}
              end
          end
        end,
        {thread, "updated"}
      )
    end
  end

  defp edits(list) when is_list(list) do
    if Enum.all?(
         list,
         &match?(%{"replace" => r, "with" => w} when is_binary(r) and is_binary(w), &1)
       ),
       do: {:ok, Enum.map(list, &{&1["replace"], &1["with"]})},
       else: {:error, invalid("Each edit is {replace, with}: the exact old text and the new.")}
  end

  defp edits(_), do: {:error, invalid("Name the edits: [{replace, with}].")}

  @doc """
  `POST docs/:slug/restore {version, why}`: the next version with an old
  version's title, summary, body, tags and questions (a tag since deleted is left
  off). `{doc}`.
  """
  def restore_json(who, slug, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, why} <- valid(Docs.check_why(body["why"])),
         {:ok, n} <- whole(body["version"], "Name the version to restore."),
         %{} = old <- (Docs.slug?(slug) && Store.version(slug, n)) || {:error, Rules.not_found()} do
      next(who, slug, nil, fn current ->
        if old.version == current.version,
          do: {:error, invalid("That is the current version already.")},
          else:
            {:ok,
             %{
               title: old.title,
               summary: old.summary,
               body: old.body,
               # Read inside the write, under the tags' lock.
               tags: Enum.filter(old.tags, &MapSet.member?(Store.tag_slugs(), &1)),
               questions: old.questions,
               deleted: false,
               why: why
             }}
      end)
    end
  end

  @doc "`POST docs/:slug/delete {why}` and `/undelete`: a version, deleted or back. Never the orientation."
  def delete_json(who, slug, body, deleted?) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_write(who),
         {:ok, why} <- valid(Docs.check_why(body["why"])) do
      next(who, slug, nil, fn current ->
        cond do
          current.orientation and deleted? ->
            {:error,
             {:conflict, "orientation",
              "The orientation cannot be deleted: every app has one, and the agents read it first."}}

          current.deleted == deleted? ->
            {:error,
             {:conflict, "unchanged",
              if(deleted?, do: "That doc is deleted already.", else: "That doc is not deleted.")}}

          true ->
            {:ok, %{deleted: deleted?, why: why}}
        end
      end)
    end
  end

  defp next(who, slug, base, change, line \\ {nil, nil}) do
    {thread, kind} = line

    with true <- Docs.slug?(slug) || {:error, Rules.not_found()} do
      case Store.next(slug, base, actor(who), cap(who), change) do
        {:ok, doc} ->
          written(lined({:ok, doc}, who, thread, kind), who)

        {:error, :not_found} ->
          {:error, Rules.not_found()}

        {:error, {:changed, current}} ->
          {:error,
           {:conflict, "changed",
            "This doc changed since version #{base}: it is at version #{current} now. Read it again.",
            [{"current", current}]}}

        {:error, e} ->
          {:error, write_error(e)}
      end
    end
  end

  defp deleted_error, do: {:conflict, "deleted", "That doc is deleted: undelete it first."}

  defp base(raw), do: whole(raw, "Name the version you read (`base`).")

  defp whole(n, _) when is_integer(n) and n > 0 and n <= @max_int, do: {:ok, n}

  defp whole(raw, sentence) when is_binary(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, n} when n > 0 and n <= @max_int -> {:ok, n}
      _ -> {:error, invalid(sentence)}
    end
  end

  defp whole(_, sentence), do: {:error, invalid(sentence)}

  defp valid({:ok, v}), do: {:ok, v}
  defp valid({:error, sentence}), do: {:error, invalid(sentence)}

  # A write, said on the lobby: an open page says a newer version exists.
  defp said(doc) do
    @store.announce(
      {:lobby,
       object([
         {"kind", "doc"},
         {"slug", doc.slug},
         {"version", doc.version},
         {"deleted", doc.deleted}
       ])}
    )
  end

  # ---------- Tags ----------

  @doc "`GET doc-tags`: `{tags}`, each `{slug, description, color, count}`."
  def tags_json(who) do
    with {:ok, who} <- who do
      {:ok, ok(note(who) ++ [{"tags", Enum.map(Store.tags(), &tag_json/1)}])}
    end
  end

  @doc "`POST doc-tags {slug, description, color, position?}`: a new tag. `{tag}`."
  def create_tag_json(who, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_tag(who),
         {:ok, slug} <- valid(Docs.check_tag_slug(body["slug"])),
         {:ok, description} <- valid(Docs.check_tag_description(body["description"])),
         {:ok, color} <- valid(Docs.check_color(body["color"] || "grey")),
         {:ok, position} <- valid(Docs.check_position(body["position"])) do
      case Store.create_tag(slug, description, color, user_of(who), position) do
        {:ok, tag} ->
          {:ok, ok(note(who) ++ [{"tag", tag_json(tag)}])}

        {:error, :taken} ->
          {:error, {:conflict, "taken", "A tag named #{slug} exists already."}}

        {:error, :full} ->
          {:error,
           {:conflict, "tags_full", "#{Docs.max_tag_count()} tags at most: delete one first."}}
      end
    end
  end

  @doc """
  `POST doc-tags/:slug {slug?, description?, color?, position?}`: a tag
  changed (`position` null: back to by name; left out: kept). A new
  slug is written on every doc's current version (past versions keep the
  old). `{tag}`.
  """
  def update_tag_json(who, slug, body) do
    with {:ok, who} <- who,
         %{} <- body || {:error, invalid("That is not a request.")},
         :ok <- may_tag(who),
         %{} = tag <- Store.tag(slug) || {:error, Rules.not_found()},
         {:ok, new_slug} <- valid(Docs.check_tag_slug(body["slug"] || tag.slug)),
         {:ok, description} <-
           valid(Docs.check_tag_description(body["description"] || tag.description)),
         {:ok, color} <- valid(Docs.check_color(body["color"] || tag.color)),
         {:ok, position} <-
           valid(Docs.check_position(Map.get(body, "position", tag.position))) do
      case Store.update_tag(slug, new_slug, description, color, position) do
        {:ok, tag} ->
          {:ok, ok(note(who) ++ [{"tag", tag_json(tag)}])}

        {:error, :taken} ->
          {:error, {:conflict, "taken", "A tag named #{new_slug} exists already."}}

        {:error, :scope_clash} ->
          {:error,
           {:conflict, "scope",
            "A doc would then carry two tags of one scope: change those docs first."}}

        {:error, :not_found} ->
          {:error, Rules.not_found()}
      end
    end
  end

  @doc "`POST doc-tags/:slug/delete`: the tag gone, taken off every doc's current version. `{}`."
  def delete_tag_json(who, slug) do
    with {:ok, who} <- who,
         :ok <- may_tag(who) do
      case Store.delete_tag(slug) do
        :ok -> {:ok, ok(note(who))}
        {:error, :not_found} -> {:error, Rules.not_found()}
      end
    end
  end

  defp user_of({:person, user_id, _}), do: user_id
  defp user_of(_), do: nil

  # ---------- JSON ----------

  # `role_at_write`: a person's role when they wrote the version (owner or
  # member); null for an agent and the library.
  defp by_json(by),
    do:
      object([
        {"kind", by.kind},
        {"id", by.id},
        {"name", by.name},
        {"role_at_write", by[:role]}
      ])

  @doc "A doc in full (one version)."
  def doc_json(doc, extra \\ []) do
    object(
      [
        {"slug", doc.slug},
        {"title", doc.title},
        {"summary", doc.summary},
        {"body", doc.body},
        {"tags", doc.tags},
        {"version", doc.version},
        {"latest", doc.latest},
        {"orientation", doc.orientation},
        {"deleted", doc.deleted},
        {"why", doc.why},
        {"by", by_json(doc.by)},
        {"at_ms", doc.at_ms},
        {"questions", Map.get(doc, :questions, [])}
      ] ++ extra
    )
  end

  # The docs, views and queries a doc's text references, as they are now
  # (docs/workshop.md, "Docs in the chat"): people's alone; an agent reads
  # the words as written.
  defp body_links({:person, _, _}, doc) do
    pairs = Rules.links(doc.body)

    [
      {"links",
       pairs
       |> Workshop.Docs.Links.of(Workshop.Docs.Links.resolve(pairs))
       |> Enum.map(&Workshop.Wire.link_json/1)}
    ]
  end

  defp body_links(_agent, _doc), do: []

  defp item_json(doc) do
    object([
      {"slug", doc.slug},
      {"title", doc.title},
      {"summary", doc.summary},
      {"tags", doc.tags},
      {"version", doc.version},
      {"orientation", doc.orientation},
      {"why", doc.why},
      {"by", by_json(doc.by)},
      {"at_ms", doc.at_ms}
    ])
  end

  defp version_json(doc) do
    object([
      {"version", doc.version},
      {"title", doc.title},
      {"tags", doc.tags},
      {"deleted", doc.deleted},
      {"why", doc.why},
      {"by", by_json(doc.by)},
      {"at_ms", doc.at_ms}
    ])
  end

  defp tag_json(tag) do
    object([
      {"slug", tag.slug},
      {"description", tag.description},
      {"color", tag.color},
      {"position", tag.position},
      {"count", tag.count}
    ])
  end
end
