defmodule Workshop.Handlers.Truths do
  @moduledoc """
  The knowledge base's doors (docs/workshop.md, "Truths"), for agents
  under `<path>/agent` (both kinds) and for people under `path`:

      GET  agent/brief                     the pinned set, the index, the counts
      GET  agent/truths/search?q=&tag=&limit=
      GET  agent/truths?tag=&before=
      GET  agent/truths/:id                410 for a withheld truth
      POST agent/truths                    a truth and its line (a builder: its own thread)
      POST agent/truths/:id/links, /unlink, /tags, /retire, /dispute
      GET  truths?q=&tag=&state=&sort=&before=, GET truths/pinned, GET truths/:id
      POST truths/:id/confirm, /dispute, /keep, /pin, /unpin, /retire

  Every agent read is live truths only (`Workshop.Truths.Store.live_sql/1`
  in its query, `Workshop.Truths.agent_may_read?/2` for a truth in hand)
  and starts with `Workshop.Truths.note/0`. A builder writes only in the
  threads it owns and changes only truths born in them (403); people never
  write a truth, and every people's door asks `Workshop.Rules.enter/1`.

  Nothing here answers, posts, spends or withdraws a card.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Rules, Truths}
  alias Workshop.Handlers.{Agent, People}
  alias Workshop.Truths.Store
  alias Workshop.Truths.Wire, as: TW

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  defp note, do: {"note", Truths.note()}

  defp store_id(%{kind: "builder", id: id}), do: id
  defp store_id(_deployer), do: nil

  defp positive(raw) when is_integer(raw) and raw > 0, do: {:ok, raw}

  defp positive(raw) when is_binary(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, id} when id > 0 -> {:ok, id}
      _ -> {:error, Rules.not_found()}
    end
  end

  defp positive(_), do: {:error, Rules.not_found()}

  defp not_a_request, do: {:error, invalid("That is not a request.")}

  # The thread an agent writes a line in: one it may read, and, for a
  # builder, one it owns (403 otherwise).
  defp writable_thread(agent, id) when is_integer(id) and id > 0 do
    case @store.agent_thread(id) do
      nil ->
        {:error, Rules.not_found()}

      thread ->
        with :ok <- Agent.owns(agent, thread), do: {:ok, thread}
    end
  end

  defp writable_thread(_agent, _id), do: not_a_request()

  @doc """
  Whether an agent may change a truth born in thread `thread_id`: the
  deployer any; a builder only one born in a thread it owns now (403
  `not_your_truth`).
  """
  def owns_truth(%{kind: "deployer"}, _thread_id), do: :ok

  def owns_truth(%{kind: "builder"} = agent, thread_id) when is_integer(thread_id) do
    case @store.agent_thread(thread_id) do
      nil ->
        {:error, Truths.not_your_truth_error()}

      thread ->
        case Agent.owns(agent, thread) do
          :ok -> :ok
          _ -> {:error, Truths.not_your_truth_error()}
        end
    end
  end

  def owns_truth(_agent, _thread_id), do: {:error, Truths.not_your_truth_error()}

  # The truth's birth thread, read under its lock (`Store` passes the
  # locked row; its thread is read again here).
  defp owns_locked(agent) do
    fn locked ->
      case Store.get(locked.id) do
        nil -> {:error, Rules.not_found()}
        t -> owns_truth(agent, t.thread_id)
      end
    end
  end

  # ---------- Agents: reads ----------

  @doc """
  `GET brief`: `{note, pinned, withheld_pinned, index, counts, library}`.
  Counts `boots` for each pinned truth delivered.
  """
  def brief_json(_agent, now_ms) do
    b = Store.brief()
    Store.bump(:boots, Enum.map(b.pinned, & &1.id))

    {:ok,
     ok([
       note(),
       {"pinned", Enum.map(b.pinned, &TW.truth_json/1)},
       {"withheld_pinned", b.withheld_pinned},
       {"index",
        Enum.map(b.index, fn {tag, rows} ->
          object([{"tag", tag}, {"truths", Enum.map(rows, &TW.one_liner_json(&1, now_ms))}])
        end)},
       {"counts",
        object([
          {"live", b.counts.live},
          {"pinned", b.counts.pinned},
          {"disputed", b.counts.disputed}
        ])},
       {"library",
        object([
          {"version", Workshop.version()},
          {"migration", Workshop.Migration.current_version()}
        ])}
     ])}
  end

  @doc "`GET truths/search?q=&tag=&limit=`: `{note, truths}`, live only. Counts `finds`."
  def search_json(_agent, params) do
    with {:ok, q} <- query(params["q"]),
         {:ok, tag} <- tag_param(params["tag"]),
         {:ok, limit} <- limit(params["limit"]) do
      found = Store.search_live(q, tag, limit)
      Store.bump(:finds, Enum.map(found, & &1.id))
      {:ok, ok([note(), {"truths", Enum.map(found, &TW.truth_json/1)}])}
    end
  end

  defp query(q) when is_binary(q) do
    q = String.trim(q)

    cond do
      q == "" -> {:error, invalid("Search for some words.")}
      Workshop.Text.length(q) > Truths.max_query() -> {:error, invalid("200 characters at most.")}
      true -> {:ok, q}
    end
  end

  defp query(_), do: {:error, invalid("Search for some words.")}

  defp tag_param(nil), do: {:ok, nil}
  defp tag_param(""), do: {:ok, nil}

  defp tag_param(tag) when is_binary(tag) do
    case Truths.check_tags([tag]) do
      {:ok, [t]} -> {:ok, t}
      {:error, sentence} -> {:error, invalid(sentence)}
    end
  end

  defp tag_param(_), do: not_a_request()

  defp limit(nil), do: {:ok, Truths.search_default()}

  defp limit(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, n} when n >= 1 and n <= 20 -> {:ok, n}
      _ -> {:error, invalid("A limit is 1 to 20.")}
    end
  end

  defp before(nil), do: 0

  defp before(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, n} when n > 0 -> n
      _ -> 0
    end
  end

  @doc "`GET truths?tag=&before=`: `{note, truths, more}`, live only, newest first, 100 a page."
  def list_json(_agent, params) do
    with {:ok, tag} <- tag_param(params["tag"]) do
      page = Store.list_live(tag, before(params["before"]), Truths.agent_page() + 1)
      more? = length(page) > Truths.agent_page()
      page = Enum.take(page, Truths.agent_page())

      {:ok,
       ok([
         note(),
         {"truths", Enum.map(page, &TW.truth_json/1)},
         {"more", if(more?, do: List.last(page).id)}
       ])}
    end
  end

  @doc """
  `GET truths/:id`: `{note, truth, links_out, links_in, history}`; a
  withheld truth is 410 `withheld` (its id, state and successor, never its
  words). Counts `gets`.
  """
  def get_json(_agent, raw_id) do
    with {:ok, id} <- positive(raw_id),
         %{} = t <- Store.get(id) || {:error, Rules.not_found()},
         true <- Truths.agent_may_read?(t, nil) || {:error, withheld(410, t)} do
      Store.bump(:gets, [id])

      links_in =
        for l <- Store.links_in(id), l.truth && Truths.agent_may_read?(l.truth, nil) do
          object([
            {"id", l.id},
            {"note", l.note},
            {"line", l.truth.line},
            {"use_when", l.truth.use_when}
          ])
        end

      {:ok,
       ok([
         note(),
         {"truth", TW.truth_json(t)},
         {"links_out", Enum.map(Store.links_out(id), &TW.agent_link_json/1)},
         {"links_in", links_in},
         {"history", Enum.map(Store.history(t), &TW.agent_history_json/1)}
       ])}
    end
  end

  defp withheld(status, t),
    do: Truths.withheld_error(status, [%{id: t.id, state: t.state, replaced_by: t.replaced_by}])

  # ---------- Agents: writes ----------

  # A truth an agent's write names: there (404 otherwise) and live, or,
  # where `disputed_ok?` (a replacement, a retirement), disputed; else 422
  # `withheld`, naming it. Read again under its lock by the write (a lost
  # race there is 409 `changed`).
  defp named_truth(id, disputed_ok? \\ false) do
    case Store.get(id) do
      nil ->
        {:error, Rules.not_found()}

      %{state: "active"} = t ->
        {:ok, t}

      %{state: "disputed"} = t when disputed_ok? ->
        {:ok, t}

      t ->
        {:error, withheld(422, t)}
    end
  end

  defp named_replaces(nil), do: :ok

  defp named_replaces(id) do
    with {:ok, _} <- named_truth(id, true), do: :ok
  end

  defp int_field(body, key) do
    case Map.fetch(body, key) do
      {:ok, v} when is_integer(v) and v > 0 -> {:ok, v}
      _ -> not_a_request()
    end
  end

  defp opt_int(body, key) do
    case Map.get(body, key) do
      nil -> {:ok, nil}
      v when is_integer(v) and v > 0 -> {:ok, v}
      _ -> not_a_request()
    end
  end

  defp links_field(%{"links" => links}) when is_list(links) do
    if length(links) > Truths.max_links() do
      {:error, invalid("Ten pointers out of a truth at most.")}
    else
      Enum.reduce_while(links, {:ok, []}, fn
        %{"to" => to, "note" => note}, {:ok, acc} when is_integer(to) and to > 0 ->
          case Truths.check_note(note) do
            {:ok, n} -> {:cont, {:ok, [{to, n} | acc]}}
            {:error, e} -> {:halt, {:error, e}}
          end

        _, _ ->
          {:halt, not_a_request()}
      end)
      |> case do
        {:ok, list} -> {:ok, list |> Enum.reverse() |> Enum.uniq_by(&elem(&1, 0))}
        e -> e
      end
    end
  end

  defp links_field(%{"links" => _}), do: not_a_request()
  defp links_field(_), do: {:ok, []}

  @doc """
  `POST truths {thread_id, line, use_when, body?, tags, links?, replaces?}`:
  a truth, its pointers and its `truth` line in the thread, in one
  transaction. A builder: its own thread (403 `not_your_thread`), and with
  `replaces` a truth born in a thread it owns (403 `not_your_truth`).
  `{note, truth, message}`.
  """
  def create_json(agent, body, now_ms) when is_map(body) do
    with {:ok, thread_id} <- int_field(body, "thread_id"),
         {:ok, thread} <- writable_thread(agent, thread_id),
         {:ok, draft} <- Truths.check_draft(body),
         {:ok, links} <- links_field(body),
         {:ok, replaces} <- opt_int(body, "replaces"),
         :ok <- named_replaces(replaces),
         :ok <- cites_live(Enum.map(links, &elem(&1, 0))),
         {:ok, made} <-
           Store.create(%{
             line: draft.line,
             use_when: draft.use_when,
             body: draft.body,
             tags: draft.tags,
             links: links,
             replaces: replaces,
             thread_id: thread.id,
             agent_id: store_id(agent),
             ok_to_replace: owns_locked(agent)
           })
           |> gone_is_error() do
      t = Store.get(made.truth_id)
      said(thread, made.message, made.events)
      lobby(t)
      if made.replaced, do: lobby(Store.get(made.replaced.id))
      _ = now_ms

      {:ok,
       ok([
         note(),
         {"truth", TW.truth_json(t)},
         {"message", agent_line(made.message, thread.title)}
       ])}
    end
  end

  def create_json(_agent, _body, _now_ms), do: not_a_request()

  defp gone_is_error({:ok, v}), do: {:ok, v}
  defp gone_is_error({:error, e}), do: {:error, e}

  defp agent_line(message, title),
    do:
      message
      |> List.wrap()
      |> TW.decorate_agent()
      |> hd()
      |> Workshop.Wire.agent_message_json(title)

  # A new line said on its thread's channel (with what it carries of
  # truths), and the bell's events said on the lobby.
  defp said(thread, message, events) do
    [decorated] = TW.decorate_people([message])
    People.announce_message(thread, decorated, nil)
    # The bell's entries are heard by every bell through the lobby's
    # `truth` line that follows each transition.
    _ = events
    :ok
  end

  # Every birth and transition, on the lobby: `{kind: "truth", id, state,
  # pinned}` (no thread: no unread, no order).
  defp lobby(nil), do: :ok

  defp lobby(t) do
    @store.announce(
      {:lobby,
       object([{"kind", "truth"}, {"id", t.id}, {"state", t.state}, {"pinned", t.pinned}])}
    )
  end

  @doc "`POST truths/:id/links {to, note}`: a pointer. `{link}`."
  def link_json(agent, raw_id, body) do
    with {:ok, from} <- positive(raw_id),
         {:ok, to} <- int_field(body || %{}, "to"),
         {:ok, note} <- Truths.check_note(body["note"]),
         {:ok, _} <- named_truth(from),
         :ok <- cites_live([to]),
         {:ok, link} <- Store.link(from, to, note, store_id(agent), owns_locked(agent)) do
      {:ok, ok([{"link", object([{"from", link.from}, {"to", link.to}, {"note", link.note}])}])}
    end
  end

  @doc "`POST truths/:id/unlink {to}`: the pointer removed. `{}`."
  def unlink_json(agent, raw_id, body) do
    with {:ok, from} <- positive(raw_id),
         {:ok, to} <- int_field(body || %{}, "to"),
         :ok <- Store.unlink(from, to, owns_locked(agent)) do
      {:ok, ok([])}
    end
  end

  @doc "`POST truths/:id/tags {tags}`: the set, replaced. `{note, truth}`."
  def tags_json(agent, raw_id, body) do
    with {:ok, id} <- positive(raw_id),
         {:ok, tags} <- tags_field(body),
         {:ok, _} <- named_truth(id),
         :ok <- Store.set_tags(id, tags, owns_locked(agent)) do
      {:ok, ok([note(), {"truth", TW.truth_json(Store.get(id))}])}
    end
  end

  defp tags_field(%{"tags" => tags}) do
    case Truths.check_tags(tags) do
      {:ok, t} -> {:ok, t}
      {:error, sentence} -> {:error, invalid(sentence)}
    end
  end

  defp tags_field(_), do: not_a_request()

  @doc """
  `POST truths/:id/retire {thread_id, reason}`: ended, with its `truth`
  line in that thread (a builder: its own thread, a truth born in one).
  `{note, truth, message}`.
  """
  def retire_json(agent, raw_id, body) do
    with {:ok, id} <- positive(raw_id),
         {:ok, thread_id} <- int_field(body || %{}, "thread_id"),
         {:ok, thread} <- writable_thread(agent, thread_id),
         {:ok, reason} <- Truths.check_retire_reason(body["reason"]),
         {:ok, _} <- named_truth(id, true),
         {:ok, done} <-
           Store.retire(
             id,
             reason,
             {:agent, store_id(agent)},
             {thread.id, store_id(agent)},
             owns_locked(agent)
           ) do
      t = Store.get(id)
      said(thread, done.message, done.events)
      lobby(t)

      # Retired, it is withheld: by id and state, never its words.
      {:ok,
       ok([
         note(),
         {"truth", TW.agent_history_json(t)},
         {"message", agent_line(done.message, thread.title)}
       ])}
    end
  end

  @doc """
  `POST truths/:id/dispute {reason}`: an agent says a truth is wrong:
  disputed now, withheld from every agent, a correction thread opened (the
  deployer's). `{thread}`; one open already: 409 `open` with `thread_id`.
  """
  def dispute_json(agent, raw_id, body, now_ms) do
    with {:ok, id} <- positive(raw_id),
         {:ok, reason} <- Truths.check_dispute_reason((body || %{})["reason"], false) do
      dispute(id, {:agent, store_id(agent)}, agent.name, reason, now_ms, fn thread, _t ->
        [{"thread", Workshop.Wire.thread_json(thread, 0, now_ms)}]
      end)
    end
  end

  defp dispute(id, by, name, reason, now_ms, answer) do
    case Store.dispute(id, by, name, reason) do
      {:ok, d} ->
        thread = @store.thread(d.thread_id)
        Enum.each(d.messages, &said_in(&1))
        t = Store.get(id)
        lobby(t)
        @store.announce(:inbox)
        _ = now_ms
        {:ok, ok(answer.(thread, t))}

      {:error, {:open, thread_id}} ->
        {:error,
         {:conflict, "open", "That truth is already being corrected.", [{"thread_id", thread_id}]}}

      {:error, :not_live} ->
        {:error, Truths.not_live_error()}

      {:error, e} ->
        {:error, e}
    end
  end

  defp said_in(message) do
    case @store.thread(message.thread_id) do
      nil -> :ok
      thread -> said(thread, message, [])
    end
  end

  @doc """
  An agent's message with `cites` (at most ten, each live): `post` writes
  the message and answers `{:ok, message}`; it runs in one transaction
  with the citations, which hold each truth FOR SHARE, so a citation of a
  truth disputed meanwhile writes nothing. A withheld one: 422 `withheld`,
  naming the ids, nothing written.
  """
  def with_cites(_agent, [], post), do: post.()

  def with_cites(agent, cites, post) do
    case Store.not_live(cites) do
      [] ->
        result =
          Store.transaction(fn ->
            case post.() do
              {:ok, message} ->
                Store.cite!(message, store_id(agent), cites)
                message

              {:error, e} ->
                Store.rollback(e)
            end
          end)

        result

      withheld ->
        {:error, Truths.withheld_error(422, withheld)}
    end
  end

  @doc "`:ok` when every truth named is live; else 422 `withheld` naming them."
  def cites_live([]), do: :ok

  def cites_live(ids) do
    case Store.not_live(ids) do
      [] -> :ok
      withheld -> {:error, Truths.withheld_error(422, withheld)}
    end
  end

  @doc """
  `cites` as a request sends it: JSON numbers, or a form's `cites[]`
  strings of digits. At most ten. `{:ok, ids}` or the refusal.
  """
  def cites_field(nil), do: {:ok, []}

  def cites_field(list) when is_list(list) do
    ids =
      Enum.map(list, fn
        n when is_integer(n) and n > 0 ->
          n

        s when is_binary(s) ->
          case Rules.parse_bounded(s) do
            {:ok, n} when n > 0 -> n
            _ -> nil
          end

        _ ->
          nil
      end)

    cond do
      Enum.any?(ids, &is_nil/1) -> not_a_request()
      length(Enum.uniq(ids)) > Truths.max_cites() -> {:error, invalid("Ten cites at most.")}
      true -> {:ok, Enum.uniq(ids)}
    end
  end

  def cites_field(%{} = indexed),
    do: indexed |> Enum.sort_by(fn {k, _} -> k end) |> Enum.map(&elem(&1, 1)) |> cites_field()

  def cites_field(_), do: not_a_request()

  @doc "An agent's lines (a thread's, the inbox's), decorated with what they carry of truths."
  def agent_lines(messages), do: TW.decorate_agent(messages)

  @doc "An agent's read of a thread: `{truth}` on a correction thread it may read it in, else nil."
  def agent_correction(thread_id), do: TW.agent_correction(thread_id)

  @doc "People's messages, decorated with what they carry of truths."
  def people_lines(messages), do: TW.decorate_people(messages)

  @doc "People's read of a thread: its correction, or nil."
  def people_correction(thread_id), do: TW.people_correction(thread_id)

  # ---------- People ----------

  @doc """
  `GET truths?q=&tag=&state=&sort=&before=`: `{truths, tags, more}`, 50 a
  page. Reads count nothing.
  """
  def people_list_json(reader, params) do
    with {:ok, _} <- Rules.enter(reader),
         {:ok, state} <- one_of(params["state"], ~w(live disputed ended all), "live"),
         {:ok, sort} <- one_of(params["sort"], ~w(recent read stale), "recent"),
         {:ok, tag} <- tag_param(params["tag"]),
         {:ok, q} <- optional_query(params["q"]) do
      size = Truths.people_page()
      from = before(params["before"])
      page = Store.people_list(state, sort, q, tag, from, size + 1)
      more? = length(page) > size
      page = Enum.take(page, size)

      more =
        cond do
          not more? -> nil
          sort == "recent" -> List.last(page).id
          true -> from + size
        end

      {:ok,
       ok([
         {"truths", Enum.map(page, &TW.truth_json/1)},
         {"tags",
          Enum.map(Store.tag_counts(state), fn {t, n} -> object([{"tag", t}, {"count", n}]) end)},
         {"more", more}
       ])}
    end
  end

  defp one_of(nil, _list, default), do: {:ok, default}
  defp one_of("", _list, default), do: {:ok, default}

  defp one_of(value, list, _default) do
    if value in list,
      do: {:ok, value},
      else: {:error, invalid("That is not one of " <> Enum.join(list, ", ") <> ".")}
  end

  defp optional_query(nil), do: {:ok, nil}
  defp optional_query(""), do: {:ok, nil}
  defp optional_query(q), do: query(q)

  @doc "`GET truths/pinned`: `{truths}`, the pinned set (live and disputed)."
  def people_pinned_json(reader) do
    with {:ok, _} <- Rules.enter(reader) do
      {:ok, ok([{"truths", Enum.map(Store.pinned(), &TW.truth_json/1)}])}
    end
  end

  @doc """
  `GET truths/:id`: `{truth, history, links_out, links_in, cited_in,
  alongside, disputes}`, any state.
  """
  def people_get_json(reader, raw_id) do
    with {:ok, _} <- Rules.enter(reader),
         {:ok, id} <- positive(raw_id),
         %{} = t <- Store.get(id) || {:error, Rules.not_found()} do
      {:ok,
       ok([
         {"truth", TW.truth_json(t)},
         {"history", Enum.map(Store.history(t), &TW.truth_json/1)},
         {"links_out", Enum.map(Store.links_out(id), &TW.people_link_json/1)},
         {"links_in", Enum.map(Store.links_in(id), &TW.people_link_json/1)},
         {"cited_in",
          Enum.map(Store.cited_in(id, 20), fn c ->
            object([
              {"thread_id", c.thread_id},
              {"title", c.title},
              {"message_id", c.message_id},
              {"at_ms", c.at_ms}
            ])
          end)},
         {"alongside",
          Enum.map(Store.alongside(id, 5), fn a ->
            object([{"id", a.id}, {"line", a.line}, {"state", a.state}, {"count", a.count}])
          end)},
         {"disputes",
          Enum.map(Store.disputes(id), fn d ->
            object([
              {"id", d.id},
              {"state", d.state},
              {"outcome", d.outcome},
              {"thread_id", d.thread_id},
              {"opened_by",
               d.opened_by && object([{"id", d.opened_by.id}, {"name", d.opened_by.name}])},
              {"at_ms", d.at_ms},
              {"resolved_at_ms", d.resolved_at_ms}
            ])
          end)}
       ])}
    end
  end

  # A person at a truth's door: a role-holder, one act of their minute,
  # the truth there, and their role allowed (else 404, as for anyone).
  defp person(reader, raw_id, act) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         :ok <- People.acting(user_id),
         {:ok, id} <- positive(raw_id),
         %{} = t <- Store.get(id) || {:error, Rules.not_found()},
         true <- Truths.person_may?(act, role, user_id, :any) || {:error, Rules.not_found()} do
      {:ok, user_id, role, t}
    end
  end

  @doc "`POST truths/:id/confirm`: an owner or member; a live truth only. `{truth}`."
  def confirm_json(reader, raw_id) do
    with {:ok, user_id, _role, t} <- person(reader, raw_id, :confirm),
         :ok <- Store.confirm(t.id, user_id) do
      t = Store.get(t.id)
      lobby(t)
      {:ok, ok([{"truth", TW.truth_json(t)}])}
    end
  end

  @doc """
  `POST truths/:id/dispute {reason?}`: an owner or member; ten a day.
  `{truth, thread}`.
  """
  def people_dispute_json(reader, raw_id, body, now_ms) do
    with {:ok, user_id, _role, t} <- person(reader, raw_id, :dispute),
         {:ok, reason} <- Truths.check_dispute_reason((body || %{})["reason"], true) do
      name = @store.name(user_id) || "Someone"

      dispute(t.id, {:user, user_id}, name, reason, now_ms, fn thread, t ->
        [{"truth", TW.truth_json(t)}, {"thread", Workshop.Wire.thread_json(thread, 0, now_ms)}]
      end)
    end
  end

  @doc """
  `POST truths/:id/keep`: an owner, or the person who disputed it; an open
  dispute only. Active again, confirmed now. `{truth}`.
  """
  def keep_json(reader, raw_id) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         :ok <- People.acting(user_id),
         {:ok, id} <- positive(raw_id),
         %{} <- Store.get(id) || {:error, Rules.not_found()},
         name = @store.name(user_id) || "Someone",
         {:ok, done} <-
           Store.keep(id, user_id, name, fn _locked, opener ->
             if Truths.person_may?(:keep, role, user_id, opener),
               do: :ok,
               else: {:error, Rules.not_found()}
           end) do
      if done.message, do: said_in(done.message)
      t = Store.get(id)
      lobby(t)
      @store.announce(:inbox)
      {:ok, ok([{"truth", TW.truth_json(t)}])}
    end
  end

  @doc "`POST truths/:id/pin` and `/unpin`: an owner; pin a live truth, thirty at most. `{truth}`."
  def pin_json(reader, raw_id, pin?) do
    with {:ok, user_id, _role, t} <- person(reader, raw_id, if(pin?, do: :pin, else: :unpin)),
         :ok <- if(pin?, do: Store.pin(t.id, user_id), else: Store.unpin(t.id)) do
      t = Store.get(t.id)
      lobby(t)
      {:ok, ok([{"truth", TW.truth_json(t)}])}
    end
  end

  @doc "`POST truths/:id/retire {reason}`: an owner. `{truth}`."
  def people_retire_json(reader, raw_id, body) do
    with {:ok, user_id, _role, t} <- person(reader, raw_id, :retire),
         {:ok, reason} <- Truths.check_retire_reason((body || %{})["reason"]),
         {:ok, _done} <- Store.retire(t.id, reason, {:user, user_id}, nil) do
      t = Store.get(t.id)
      lobby(t)
      {:ok, ok([{"truth", TW.truth_json(t)}])}
    end
  end
end
