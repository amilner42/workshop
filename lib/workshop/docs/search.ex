defmodule Workshop.Docs.Search do
  @moduledoc """
  Searching the docs as a person would (docs/workshop.md, "Searching the
  docs"): Postgres full-text search over the current version of each
  undeleted doc, computed when the search runs (no stored column, no
  index: docs number in the hundreds), in the host's text search
  configuration (`Workshop.Config.search_language/0`).

  - **Words forgive their forms**: "approves" finds "approve"; stop words
    are ignored; quotes and minus as `websearch_to_tsquery` reads them.
  - **Every word first, then any word**: when no doc holds every word,
    the same search again with any of them (`matched: "any"`), so a
    search rarely comes back empty.
  - **Ranked as a person would expect**: every word in one question beats
    every word in the title, then the summary (or tags), then the body,
    then the words spread across a doc; then Postgres's cover density
    with a question weighing most and the body least; then the newest.
  - **What matched**: where any word sits (`matched_in`), the questions
    that hold one (in full, the words marked), and up to two snippets of
    the body of about twenty words, each under the heading it sits in.

  Marks travel as a private delimiter (U+E000 opens, U+E001 closes, U+E002
  parts fragments) that `ts_headline` writes and `parts/1` turns into a
  list whose odd places are the marked words: every such character is
  taken out of the doc's text before the database marks it, so a doc
  cannot forge or break a mark, and nothing from a doc is ever HTML.

  At most two statements a search (every word, then any word), in a
  transaction with a statement timeout of #{2000} ms. A query is at most
  200 characters (the door's rule) and #{16} words.
  """

  alias Workshop.Config

  defp repo, do: Config.repo()

  @max_words 16
  @results 20
  @questions 20
  @list_page 50
  @timeout_ms 2000
  @per_minute 60
  @snippet_chars 240

  @open <<0xE000::utf8>>
  @close <<0xE001::utf8>>
  @frag <<0xE002::utf8>>
  # The three taken out of a doc's text before the database marks it.
  @private "chr(57344) || chr(57345) || chr(57346)"
  @marks "'StartSel=' || chr(57344) || ', StopSel=' || chr(57345)"

  def max_words, do: @max_words

  @doc "Each caller's searches a minute (people and agents alike)."
  def per_minute, do: @per_minute

  @doc """
  A search's statement timeout, and a view's or board's whole budget, in
  ms: #{@timeout_ms}, or lower by `config :workshop, search_timeout_ms:`.
  """
  def timeout_ms do
    case Application.get_env(:workshop, :search_timeout_ms) do
      n when is_integer(n) and n > 0 -> min(n, @timeout_ms)
      _ -> @timeout_ms
    end
  end

  def results, do: @results

  # ---------- The words (pure) ----------

  @doc """
  What a search sends the database: `%{all, any, head, last}`. `all` is
  the search as typed, cut to its first #{@max_words} words; `any` its
  plain words (none negated) joined by `or`; with `prefix: true` and a
  last word typed but not finished (no space after it, two characters
  or more, outside quotes), `last` is that word, matched as a prefix
  too, and `head` the words before it.
  """
  def words(q, opts \\ []) when is_binary(q) do
    tokens = q |> String.split(~r/\s+/u, trim: true) |> Enum.take(@max_words)
    all = Enum.join(tokens, " ")

    any =
      tokens
      |> Enum.reject(&String.starts_with?(&1, "-"))
      |> Enum.flat_map(&Regex.scan(~r/[\p{L}\p{N}]+/u, &1))
      |> List.flatten()
      |> Enum.map(&String.downcase/1)
      |> Enum.reject(&(&1 in ["or", "and"]))
      |> Enum.uniq()
      |> Enum.take(@max_words)
      |> Enum.join(" or ")

    last = List.last(tokens)

    prefix? =
      Keyword.get(opts, :prefix, false) and last != nil and
        not String.match?(q, ~r/\s$/u) and
        String.match?(last, ~r/^[\p{L}\p{N}]{2,40}$/u) and
        rem(length(String.split(all, "\"")) - 1, 2) == 0

    if prefix?,
      do: %{
        all: all,
        any: any,
        head: tokens |> Enum.drop(-1) |> Enum.join(" "),
        last: String.downcase(last)
      },
      else: %{all: all, any: any, head: nil, last: nil}
  end

  @doc """
  A marked text from the database as parts: plain, marked, plain, ...
  (even places plain, odd places marked), whitespace runs as one space,
  at most `max` characters in all. A mark left open or a close without
  an open is dropped, never trusted.
  """
  def parts(text, max \\ @snippet_chars) when is_binary(text) do
    text
    |> String.replace(~r/\s+/u, " ")
    |> then(&Regex.split(~r/[\x{E000}\x{E001}]/u, &1, include_captures: true))
    |> Enum.reduce({[""], false}, fn
      @open, {acc, false} -> {["" | acc], true}
      @close, {acc, true} -> {["" | acc], false}
      m, state when m in [@open, @close] -> state
      s, {[cur | rest], marked} -> {[cur <> s | rest], marked}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> cut(max)
  end

  # At most `max` characters, a part cut short ending in an ellipsis.
  defp cut(parts, max) do
    {kept, _} =
      Enum.reduce(parts, {[], max}, fn p, {acc, left} ->
        cond do
          left <= 0 -> {acc, 0}
          String.length(p) <= left -> {[p | acc], left - String.length(p)}
          true -> {[String.slice(p, 0, left) <> "…" | acc], 0}
        end
      end)

    kept = Enum.reverse(kept)
    # A dangling marked part's plain partner is kept: parts start plain.
    if rem(length(kept), 2) == 0 and kept != [], do: kept ++ [""], else: kept
  end

  @doc "The plain text of parts."
  def plain(parts), do: Enum.join(parts)

  # ---------- The search ----------

  # Both queries from the words: $1 the configuration, $2 all, $3 last,
  # $4 head, $5 any, $6 whether the mode is every word.
  @qs """
  qs AS (
    SELECT c.cfg, CASE WHEN $6::boolean THEN a.allq ELSE a.anyq END AS mq, a.anyq AS aq
    FROM (SELECT $1::text::regconfig AS cfg) c,
    LATERAL (SELECT
      CASE WHEN $3::text IS NULL THEN websearch_to_tsquery(c.cfg, $2::text)
           ELSE websearch_to_tsquery(c.cfg, $4::text) &&
                (websearch_to_tsquery(c.cfg, $3::text) || to_tsquery('simple', $3::text || ':*')) END AS allq,
      CASE WHEN $3::text IS NULL THEN websearch_to_tsquery(c.cfg, $5::text)
           ELSE websearch_to_tsquery(c.cfg, $5::text) || to_tsquery('simple', $3::text || ':*') END AS anyq) a
    WHERE numnode(CASE WHEN $6::boolean THEN a.allq ELSE a.anyq END) > 0
  )
  """

  @search """
  WITH #{@qs},
  hits AS (
    SELECT d.id, d.slug, d.title, d.summary, d.tags, d.version, d.orientation, d.why,
      d.actor_kind, d.actor_role, d.actor_user, d.actor_agent, d.actor_person,
      d.inserted_at, d.body, d.questions, v.vq, v.vx, v.vd
    FROM workshop_docs d CROSS JOIN qs
    CROSS JOIN LATERAL (SELECT
      to_tsvector(qs.cfg, array_to_string(d.questions, ' ')) AS vq,
      to_tsvector(qs.cfg, translate(array_to_string(d.tags, ' '), ':-', '  ')) AS vx,
      __DOC_VECTOR__ AS vd
      OFFSET 0) v
    WHERE NOT d.superseded AND d.deleted_at IS NULL AND d.tags @> $7::text[]
      AND (v.vd || v.vq || v.vx) @@ qs.mq
  ),
  top AS (
    SELECT h.*,
      CASE WHEN h.vq @@ qs.mq THEN 4 WHEN f.vt @@ qs.mq THEN 3 WHEN f.vs @@ qs.mq THEN 2
           WHEN f.vb @@ qs.mq THEN 1 ELSE 0 END AS tier,
      ts_rank_cd('{0.1, 0.2, 0.4, 1.0}',
        setweight(h.vq, 'A') || setweight(f.vt, 'B') || setweight(f.vs, 'C') || setweight(f.vb, 'D'), qs.mq) AS rank,
      h.vq @@ qs.aq AS in_q, f.vt @@ qs.aq AS in_t, f.vs @@ qs.aq AS in_s, f.vb @@ qs.aq AS in_b
    FROM hits h CROSS JOIN qs
    CROSS JOIN LATERAL (SELECT ts_filter(h.vd, '{a}') AS vt, ts_filter(h.vd, '{b}') || h.vx AS vs,
      ts_filter(h.vd, '{c}') AS vb OFFSET 0) f
    ORDER BY tier DESC, rank DESC, h.inserted_at DESC, h.id DESC
    LIMIT $8
  )
  SELECT t.slug, t.title, t.summary, t.tags, t.version, t.orientation, t.why,
    t.actor_kind, t.actor_role, t.actor_user::text, (SELECT u.name FROM users u WHERE u.id = t.actor_user),
    t.actor_agent, (SELECT u.name FROM users u WHERE u.id = t.actor_person),
    (extract(epoch from t.inserted_at) * 1000)::bigint,
    t.in_q, t.in_t, t.in_s, t.in_b,
    ARRAY(
      SELECT ts_headline(qs.cfg, translate(x.qq, #{@private}, ''), qs.aq, 'HighlightAll=true, ' || #{@marks})
      FROM unnest(t.questions) WITH ORDINALITY AS x(qq, n)
      WHERE to_tsvector(qs.cfg, x.qq) @@ qs.aq
      ORDER BY (to_tsvector(qs.cfg, x.qq) @@ qs.mq) DESC, x.n
      LIMIT 3),
    CASE WHEN t.in_b THEN coalesce((
      SELECT jsonb_agg(jsonb_build_array(s.heading,
        ts_headline(qs.cfg, left(s.text, 20000), qs.aq,
          'MaxFragments=2, MaxWords=20, MinWords=10, ' || #{@marks} || ', FragmentDelimiter=' || chr(57346)))
        ORDER BY s.rank DESC, s.n)
      FROM (
        SELECT p.n, p.heading, p.text, ts_rank_cd(to_tsvector(qs.cfg, p.text), qs.mq) AS rank
        FROM (
          -- The body's sections by the line rule `Workshop.Docs.Sections`
          -- applies: a heading line outside a fence starts one.
          SELECT h.sec AS n, max(h.heading) AS heading,
            string_agg(h.line, E'\n' ORDER BY h.ln) FILTER (WHERE NOT h.is_head) AS text
          FROM (
            SELECT f.ln, f.line, f.is_head,
              CASE WHEN f.is_head THEN substring(f.line from '^\#{1,6}[ \t]+(.*)$') END AS heading,
              sum(f.is_head::int) OVER (ORDER BY f.ln) AS sec
            FROM (
              SELECT l.ln, l.line,
                l.line ~ '^\#{1,6}[ \t]' AND coalesce(sum(l.fence::int) OVER
                  (ORDER BY l.ln ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) % 2 = 0 AS is_head
              FROM (
                SELECT x.ln, x.line, x.line ~ '^ {0,3}(```|~~~)' AS fence
                FROM regexp_split_to_table(translate(t.body, #{@private}, ''), E'\n')
                     WITH ORDINALITY AS x(line, ln)
              ) l
            ) f
          ) h
          GROUP BY h.sec
        ) p
        WHERE to_tsvector(qs.cfg, p.text) @@ qs.aq
        ORDER BY rank DESC, p.n
        LIMIT 2
      ) s), '[]'::jsonb) ELSE '[]'::jsonb END
  FROM top t CROSS JOIN qs
  ORDER BY t.tier DESC, t.rank DESC, t.inserted_at DESC, t.id DESC
  """

  # Title (weight A), summary (B) and body (C): under the default
  # "english", the stored, generated `search` column of exactly that shape
  # (migration v12), so a search parses no body but its results'; under
  # any other configuration, parsed as the search runs.
  @search_stored String.replace(@search, "__DOC_VECTOR__", "d.search")
  @search_computed String.replace(
                     @search,
                     "__DOC_VECTOR__",
                     "(setweight(to_tsvector(qs.cfg, d.title), 'A') || " <>
                       "setweight(to_tsvector(qs.cfg, coalesce(d.summary, '')), 'B') || " <>
                       "setweight(to_tsvector(qs.cfg, d.body), 'C'))"
                   )

  @doc """
  The docs search's match as a condition on `d` (a current doc row), for
  another statement (a view's list): every word of the text in `q_ref`,
  in the configuration in `cfg_ref` (both parameter references such as
  `"$1"`), over questions, title, summary, tags and body. `lang` only
  picks between two fixed fragments; it is never written into the SQL.
  """
  def matches_sql(lang, q_ref, cfg_ref) when is_binary(lang) do
    cfg = "#{cfg_ref}::text::regconfig"

    doc =
      if lang == "english",
        do: "d.search",
        else:
          "(setweight(to_tsvector(#{cfg}, d.title), 'A') || " <>
            "setweight(to_tsvector(#{cfg}, coalesce(d.summary, '')), 'B') || " <>
            "setweight(to_tsvector(#{cfg}, d.body), 'C'))"

    "(#{doc} || to_tsvector(#{cfg}, array_to_string(d.questions, ' ')) || " <>
      "to_tsvector(#{cfg}, translate(array_to_string(d.tags, ' '), ':-', '  '))) " <>
      "@@ websearch_to_tsquery(#{cfg}, #{q_ref}::text)"
  end

  defp search_sql("english"), do: @search_stored
  defp search_sql(_), do: @search_computed

  @doc """
  The docs matching `q`, best first, at most #{@results}: `{:ok,
  %{matched: "all" | "any", results: [result]}}`, or `{:error, :slow}`
  when the statement timeout ran out. `tags` narrows to docs carrying
  every one. A result is the doc's list fields and `matched_in`,
  `matched_questions` (parts) and `snippets` (`%{heading, parts}`).
  """
  def run(q, tags, opts \\ []) do
    w = words(q, opts)
    limit = Keyword.get(opts, :limit, @results)
    lang = Config.search_language()
    sql = search_sql(lang)
    params = fn all? -> [lang, w.all, w.last, w.head, w.any, all?, tags, limit] end

    timed(fn ->
      case repo().query!(sql, params.(true)).rows do
        [] when w.any != "" or w.last != nil ->
          %{matched: "any", results: Enum.map(repo().query!(sql, params.(false)).rows, &result/1)}

        rows ->
          %{matched: "all", results: Enum.map(rows, &result/1)}
      end
    end)
  end

  defp result([
         slug,
         title,
         summary,
         tags,
         version,
         orientation,
         why,
         kind,
         role,
         user_id,
         user_name,
         agent_id,
         person_name,
         at_ms,
         in_q,
         in_t,
         in_s,
         in_b,
         questions,
         snippets
       ]) do
    %{
      slug: slug,
      title: title,
      summary: summary,
      tags: tags || [],
      version: version,
      orientation: orientation,
      why: why,
      by: Map.put(by(kind, user_id, user_name, agent_id, person_name), :role, role),
      at_ms: at_ms,
      matched_in:
        for(
          {f, true} <- [{"question", in_q}, {"title", in_t}, {"summary", in_s}, {"body", in_b}],
          do: f
        ),
      matched_questions: Enum.map(questions, &parts(&1, 400)),
      snippets: snippets_of(snippets)
    }
  end

  defp snippets_of(pairs) do
    pairs
    |> Enum.flat_map(fn [heading, text] ->
      h = if heading, do: Workshop.Docs.Sections.clean(heading)

      text
      |> String.split(@frag)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map(&%{heading: if(h in [nil, ""], do: nil, else: h), parts: parts(&1)})
    end)
    |> Enum.take(2)
  end

  defp by("user", id, name, _, _), do: %{kind: "user", id: id, name: name || "Someone"}
  defp by("deployer", _, _, _, _), do: %{kind: "deployer", id: nil, name: "The agent"}

  defp by("builder", _, _, agent_id, person),
    do: %{kind: "builder", id: agent_id, name: (person || "Someone") <> "'s agent"}

  defp by(_, _, _, _, _), do: %{kind: "library", id: nil, name: "The library"}

  # ---------- The questions alone ----------

  @questions_sql """
  WITH #{@qs},
  hit AS (
    SELECT x.qq, d.slug, d.title, ts_rank_cd(v.v, qs.mq) AS rank, d.inserted_at, d.id, x.n
    FROM workshop_docs d CROSS JOIN qs
    CROSS JOIN LATERAL unnest(d.questions) WITH ORDINALITY AS x(qq, n)
    CROSS JOIN LATERAL (SELECT to_tsvector(qs.cfg, x.qq) AS v OFFSET 0) v
    WHERE NOT d.superseded AND d.deleted_at IS NULL AND v.v @@ qs.mq
    ORDER BY rank DESC, d.inserted_at DESC, d.id DESC, x.n
    LIMIT $7
  )
  SELECT ts_headline(qs.cfg, translate(h.qq, #{@private}, ''), qs.aq, 'HighlightAll=true, ' || #{@marks}),
    h.slug, h.title
  FROM hit h CROSS JOIN qs
  ORDER BY h.rank DESC, h.inserted_at DESC, h.id DESC, h.n
  """

  @doc """
  The questions matching `q` (every word, else any word), best first, at
  most #{@questions}: `{:ok, %{matched, questions: [%{parts, question,
  slug, title}]}}`, or `{:error, :slow}`.
  """
  def questions(q, opts \\ []) do
    w = words(q, opts)

    params = fn all? ->
      [Config.search_language(), w.all, w.last, w.head, w.any, all?, @questions]
    end

    shape = fn rows ->
      Enum.map(rows, fn [text, slug, title] ->
        p = parts(text, 400)
        %{question: plain(p), parts: p, slug: slug, title: title}
      end)
    end

    timed(fn ->
      case repo().query!(@questions_sql, params.(true)).rows do
        [] when w.any != "" or w.last != nil ->
          %{matched: "any", questions: shape.(repo().query!(@questions_sql, params.(false)).rows)}

        rows ->
          %{matched: "all", questions: shape.(rows)}
      end
    end)
  end

  @doc """
  Every question, by doc (current, undeleted docs with one or more, by
  title), #{@list_page} docs a page from `offset`: `{docs: [%{slug, title,
  questions}], more}` (`more` the next offset, or nil).
  """
  def question_list(offset) do
    rows =
      repo().query!(
        "SELECT slug, title, questions FROM workshop_docs " <>
          "WHERE NOT superseded AND deleted_at IS NULL AND cardinality(questions) > 0 " <>
          "ORDER BY lower(title), id LIMIT $1 OFFSET $2",
        [@list_page + 1, offset]
      ).rows

    %{
      docs:
        rows
        |> Enum.take(@list_page)
        |> Enum.map(fn [slug, title, qs] -> %{slug: slug, title: title, questions: qs} end),
      more: if(length(rows) > @list_page, do: offset + @list_page)
    }
  end

  # The search proper, bounded.
  defp timed(fun), do: bounded(fun)

  @doc """
  Runs `fun` as a search runs (docs/workshop.md, "Searching the docs"):
  holding one of the node's search slots (`Workshop.Docs.SearchSlots`;
  none free after a brief wait: `{:error, :busy}`), in one transaction
  with the statement timeout (`timeout_ms/0`). A statement that runs out
  of it, or a `deadline!/1` past its budget, is `{:error, :slow}`, never
  a 500. Else `{:ok, fun's value}`.
  """
  def bounded(fun) do
    case Workshop.Docs.SearchSlots.acquire() do
      :busy ->
        {:error, :busy}

      {:ok, slot} ->
        try do
          repo().transaction(fn ->
            repo().query!("SET LOCAL statement_timeout = #{timeout_ms()}", [])

            try do
              fun.()
            rescue
              e in Postgrex.Error ->
                if match?(%{postgres: %{code: :query_canceled}}, e),
                  do: repo().rollback(:slow),
                  else: reraise(e, __STACKTRACE__)
            end
          end)
        after
          Workshop.Docs.SearchSlots.release(slot)
        end
    end
  end

  @doc "The monotonic time a bounded run of several statements must end by."
  def deadline, do: System.monotonic_time(:millisecond) + timeout_ms()

  @doc "Inside `bounded/1`: past `deadline`, the run ends as `{:error, :slow}`."
  def deadline!(deadline) do
    if System.monotonic_time(:millisecond) > deadline, do: repo().rollback(:slow), else: :ok
  end
end
