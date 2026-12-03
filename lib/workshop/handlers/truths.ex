defmodule Workshop.Handlers.Truths do
  @moduledoc """
  The knowledge base's doors (docs/workshop.md, "Truths"), for agents
  under `<path>/agent` and for people under `path`:

      GET  agent/brief                     pinned, the index, the unreviewed, the counts
      GET  agent/truths/search?q=&tag=&limit=
      GET  agent/truths?tag=&before=
      GET  agent/truths/:id                410 for a withheld truth
      POST agent/truths                    a truth and its line (a builder: its own thread)
      POST agent/truths/:id/links, /unlink, /tags, /retire
      POST agent/truths/:id/dispute        the deployer: a dispute; a builder: a flag
      POST agent/truths/:id/dismiss        the deployer: the truth's flags dismissed
      GET  truths?q=&tag=&state=&sort=&before=, GET truths/pinned, GET truths/:id
      POST truths/:id/confirm, /dispute, /dismiss, /keep, /pin, /unpin, /retire

  Off until the host turns truths on (`Workshop.Truths.on?/0`): every write
  is 409 `truths_off`, every read empty. Every agent read is live truths
  only and carries `Workshop.Truths.note/0`. A builder writes only in the
  threads it owns, changes only truths it wrote (never a pinned one), and
  never withholds: it flags. People never write a truth; every people's
  door asks `Workshop.Rules.enter/1`.

  Nothing here answers, posts, spends or withdraws a card.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Rules, Truths}
  alias Workshop.Handlers.{Agent, People}
  alias Workshop.Truths.Store
  alias Workshop.Truths.Wire, as: TW

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  @doc "The note's field, for every agent answer that carries truths."
  def note_field, do: {"note", Truths.note()}

  defp note, do: note_field()

  defp store_id(%{kind: "builder", id: id}), do: id
  defp store_id(_deployer), do: nil

  defp on, do: if(Truths.on?(), do: :ok, else: {:error, Truths.off_error()})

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
  # builder, one it owns (403 otherwise; the store checks again under the
  # thread's lock).
  defp writable_thread(agent, id) when is_integer(id) and id > 0 do
    case @store.agent_thread(id) do
      nil -> {:error, Rules.not_found()}
      thread -> with :ok <- Agent.owns(agent, thread), do: {:ok, thread}
    end
  end

  defp writable_thread(_agent, _id), do: not_a_request()

  # Under the truth's lock: the agent may change it (the deployer any; a
  # builder only one it wrote, never a pinned one).
  defp may_change(agent) do
    fn locked ->
      if Truths.agent_may_change?(agent, %{
           agent_id: locked.agent_id,
           pinned: locked.pinned,
           reviewed: locked.reviewed
         }),
         do: :ok,
         else: {:error, Truths.not_your_truth_error()}
    end
  end

  # ---------- Agents: reads ----------

  @doc """
  `GET brief`: `{note, pinned, withheld_pinned, index, unreviewed, counts,
  library}` (docs/workshop.md, the wire: agents). Counts `boots`.
  """
  def brief_json(agent, _now_ms) do
    b =
      if Truths.on?(),
        do: Store.brief(Truths.brief_index(), Truths.brief_unreviewed()),
        else: %{
          pinned: [],
          withheld_pinned: [],
          index: [],
          index_more: false,
          tags: [],
          unreviewed: [],
          unreviewed_more: false,
          counts: %{live: 0, pinned: 0, disputed: 0, flagged: 0, unreviewed: 0}
        }

    Store.bump(:boots, Enum.map(b.pinned, & &1.id))

    {:ok,
     ok([
       note(),
       {"pinned", Enum.map(b.pinned, &TW.truth_json(&1, :agent))},
       {"withheld_pinned", b.withheld_pinned},
       {"index",
        object([
          {"truths", Enum.map(b.index, &TW.one_liner_json/1)},
          {"tags", Enum.map(b.tags, fn {t, n} -> object([{"tag", t}, {"count", n}]) end)},
          {"more", b.index_more}
        ])},
       {"unreviewed",
        object([
          {"truths", Enum.map(b.unreviewed, &TW.one_liner_json/1)},
          {"more", b.unreviewed_more}
        ])},
       {"counts",
        object([
          {"live", b.counts.live},
          {"pinned", b.counts.pinned},
          {"disputed", b.counts.disputed},
          {"flagged", b.counts.flagged},
          {"unreviewed", b.counts.unreviewed}
        ])}
       | library(agent)
     ])}
  end

  # The library's version and migration: the deployer's only (it runs the
  # host's deploys); a builder is told neither.
  defp library(%{kind: "builder"}), do: []

  defp library(_deployer),
    do: [
      {"library",
       object([
         {"version", Workshop.version()},
         {"migration", Workshop.Migration.current_version()}
       ])}
    ]

  @doc """
  `GET truths/search?q=&tag=&limit=&unreviewed=`: `{note, truths}`, live
  only; a builder's truths no owner has reviewed only with `unreviewed=1`
  (a builder's own always). Each says `unreviewed`. Counts `finds`.
  """
  def search_json(agent, params) do
    with {:ok, q} <- query(params["q"]),
         {:ok, tag} <- tag_param(params["tag"]),
         {:ok, limit} <- limit(params["limit"]),
         {:ok, scope} <- scope(agent, params["unreviewed"]) do
      found = if Truths.on?(), do: Store.search_live(q, tag, limit, scope), else: []
      Store.bump(:finds, Enum.map(found, & &1.id))
      {:ok, ok([note(), {"truths", Enum.map(found, &TW.found_json/1)}])}
    end
  end

  # `unreviewed=1`: every live truth; else a builder's unreviewed ones
  # only when the caller wrote them.
  defp scope(agent, raw) do
    case raw do
      flag when flag in [nil, "", "0", "false"] -> {:ok, {:own, store_id(agent)}}
      flag when flag in ["1", "true"] -> {:ok, :all}
      _ -> {:error, invalid("unreviewed is 1 or 0.")}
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

  @doc """
  `GET truths?tag=&before=&unreviewed=`: `{note, truths, more}`, live
  only, newest first, 100 a page; a builder's unreviewed truths as in
  search.
  """
  def list_json(agent, params) do
    with {:ok, tag} <- tag_param(params["tag"]),
         {:ok, scope} <- scope(agent, params["unreviewed"]) do
      page =
        if Truths.on?(),
          do: Store.list_live(tag, before(params["before"]), Truths.agent_page() + 1, scope),
          else: []

      more? = length(page) > Truths.agent_page()
      page = Enum.take(page, Truths.agent_page())

      {:ok,
       ok([
         note(),
         {"truths", Enum.map(page, &TW.found_json/1)},
         {"more", if(more?, do: List.last(page).id)}
       ])}
    end
  end

  @doc """
  `GET truths/:id`: `{note, truth, links_out, links_in, history,
  history_more}`; a withheld truth is 410. `links_in` leaves out the
  pointers a builder made into a truth it did not write. Counts `gets`.
  """
  def get_json(agent, raw_id) do
    with :ok <- on() |> off_is_missing(),
         {:ok, id} <- positive(raw_id),
         %{} = t <- Store.get(id) || {:error, Rules.not_found()},
         true <- Truths.agent_may_read?(t, nil) || {:error, withheld(410, t)} do
      Store.bump(:gets, [id])
      {history, more?} = Store.history(t, Truths.history_depth())

      links_in =
        for l <- Store.links_in(id),
            l.truth && Truths.agent_may_read?(l.truth, nil),
            l.by.kind != "builder" or l.by.agent_id == t.agent_id do
          TW.agent_link_json(l, store_id(agent))
        end

      {:ok,
       ok([
         note(),
         {"truth", TW.truth_json(t, :agent)},
         {"links_out", Enum.map(Store.links_out(id), &TW.agent_link_json(&1, store_id(agent)))},
         {"links_in", links_in},
         {"history", Enum.map(history, &TW.history_json/1)},
         {"history_more", more?}
       ])}
    end
  end

  defp off_is_missing(:ok), do: :ok
  defp off_is_missing(_), do: {:error, Rules.not_found()}

  defp withheld(status, t),
    do: Truths.withheld_error(status, [%{id: t.id, state: t.state, replaced_by: t.replaced_by}])

  # ---------- Agents: writes ----------

  # A truth an agent's write names: there and live, or (a replacement, a
  # retirement) disputed; else 422 `withheld`. Read again under its lock
  # by the write (a lost race there is 409 `changed`).
  defp named_truth(id, disputed_ok? \\ false) do
    case Store.get(id) do
      nil -> {:error, Rules.not_found()}
      %{state: "active"} = t -> {:ok, t}
      %{state: "disputed"} = t when disputed_ok? -> {:ok, t}
      t -> {:error, withheld(422, t)}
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
      links
      |> Enum.reduce_while({:ok, []}, fn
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
  `POST truths {thread_id, line, use_when, body?, tags, links?, replaces?,
  asked?}`: a truth, its pointers and its `truth` line, in one
  transaction. A builder: its own thread (403 `not_your_thread`), with
  `replaces` only a truth it wrote that is not pinned (403
  `not_your_truth`); 20 a day and 200 live (the deployer 100 a day).
  `{note, truth, message}`.
  """
  def create_json(agent, body, _now_ms) when is_map(body) do
    with :ok <- on(),
         {:ok, thread_id} <- int_field(body, "thread_id"),
         {:ok, thread} <- writable_thread(agent, thread_id),
         {:ok, draft} <- Truths.check_draft(body),
         {:ok, links} <- links_field(body),
         {:ok, replaces} <- opt_int(body, "replaces"),
         {:ok, asked} <- opt_int(body, "asked"),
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
             asked: asked,
             ok_to_replace: may_change(agent)
           }) do
      t = Store.get(made.truth_id)
      said(thread, made.message)
      rang(made.events)
      lobby(t)
      if made.replaced, do: lobby(Store.get(made.replaced.id))

      {:ok,
       ok([
         note(),
         {"truth", TW.agent_truth_json(t)},
         {"message", agent_line(made.message, thread.title)}
       ])}
    end
  end

  def create_json(_agent, _body, _now_ms), do: not_a_request()

  defp agent_line(message, title),
    do:
      message
      |> List.wrap()
      |> TW.decorate_agent()
      |> hd()
      |> Workshop.Wire.agent_message_json(title)

  # A new line said on its thread's channel, with what it carries of truths.
  defp said(_thread, nil), do: :ok

  defp said(thread, message) do
    [decorated] = TW.decorate_people([message])
    People.announce_message(thread, decorated, nil)
  end

  defp said_in(nil), do: :ok

  defp said_in(message) do
    case @store.thread(message.thread_id) do
      nil -> :ok
      thread -> said(thread, message)
    end
  end

  # The bell's entries, after the commit (`Workshop.Bell.rang/1`), so a
  # Telegram of an owner's hears them like any other entry.
  defp rang(events),
    do:
      Enum.each(events, fn {_kind, _truth, _thread, id} ->
        Workshop.Bell.rang({:truth_event, id})
      end)

  # Every birth and transition, on the lobby: `{kind: "truth", id, state,
  # pinned}` (no thread: no unread, no order). The bell hears it too.
  defp lobby(nil), do: :ok

  defp lobby(t) do
    @store.announce(
      {:lobby,
       object([{"kind", "truth"}, {"id", t.id}, {"state", t.state}, {"pinned", t.pinned}])}
    )
  end

  @doc "`POST truths/:id/links {to, note}`: a pointer from a truth the agent may change. `{link}`."
  def link_json(agent, raw_id, body) do
    body = body || %{}

    with :ok <- on(),
         {:ok, from} <- positive(raw_id),
         {:ok, to} <- int_field(body, "to"),
         {:ok, note} <- Truths.check_note(body["note"]),
         {:ok, _} <- named_truth(from),
         :ok <- cites_live([to]),
         {:ok, link} <- Store.link(from, to, note, store_id(agent), may_change(agent)) do
      {:ok,
       ok([
         {"link",
          object([
            {"from", link.from},
            {"to", link.to},
            {"note", link.note},
            {"by",
             object([
               {"kind", link.by.kind},
               {"agent_id", link.by.agent_id},
               {"name", link.by.name}
             ])}
          ])}
       ])}
    end
  end

  @doc "`POST truths/:id/unlink {to}`: the pointer removed. `{}`."
  def unlink_json(agent, raw_id, body) do
    with :ok <- on(),
         {:ok, from} <- positive(raw_id),
         {:ok, to} <- int_field(body || %{}, "to"),
         :ok <- Store.unlink(from, to, may_change(agent)) do
      {:ok, ok([])}
    end
  end

  @doc "`POST truths/:id/tags {tags}`: the set, replaced. `{note, truth}`."
  def tags_json(agent, raw_id, body) do
    with :ok <- on(),
         {:ok, id} <- positive(raw_id),
         {:ok, tags} <- tags_field(body),
         {:ok, _} <- named_truth(id),
         :ok <- Store.set_tags(id, tags, may_change(agent)) do
      {:ok, ok([note(), {"truth", TW.agent_truth_json(Store.get(id))}])}
    end
  end

  defp tags_field(%{"tags" => tags}) do
    with {:ok, t} <- invalid_sentence(Truths.check_tags(tags)),
         :ok <- Truths.check_content(t),
         do: {:ok, t}
  end

  defp tags_field(_), do: not_a_request()

  defp invalid_sentence({:ok, v}), do: {:ok, v}
  defp invalid_sentence({:error, sentence}), do: {:error, invalid(sentence)}

  @doc """
  `POST truths/:id/retire {thread_id, reason}`: ended, its `truth` line in
  that thread (a builder: its own thread, a truth it wrote, not pinned).
  `{note, truth, message}`, the truth withheld now: by id, state and
  author.
  """
  def retire_json(agent, raw_id, body) do
    body = body || %{}

    with :ok <- on(),
         {:ok, id} <- positive(raw_id),
         {:ok, thread_id} <- int_field(body, "thread_id"),
         {:ok, thread} <- writable_thread(agent, thread_id),
         {:ok, reason} <- Truths.check_retire_reason(body["reason"]),
         {:ok, _} <- named_truth(id, true),
         {:ok, done} <-
           Store.retire(
             id,
             reason,
             {:agent, store_id(agent)},
             {thread.id, store_id(agent)},
             may_change(agent)
           ) do
      t = Store.get(id)
      said(thread, done.message)
      rang(done.events)
      lobby(t)

      {:ok,
       ok([
         note(),
         {"truth", TW.history_json(t)},
         {"message", agent_line(done.message, thread.title)}
       ])}
    end
  end

  @doc """
  `POST truths/:id/dispute {reason}`: the deployer disputes (withheld now,
  a correction thread; twenty a day): `{thread}`. A builder flags (the
  truth stays; five a day; the owners' bell): `{flag}`.
  """
  def dispute_json(%{kind: "builder"} = agent, raw_id, body, _now_ms) do
    with :ok <- on(),
         {:ok, id} <- positive(raw_id),
         {:ok, reason} <- Truths.check_dispute_reason((body || %{})["reason"], false),
         :ok <- flag_length(reason),
         {:ok, flagged} <- Store.flag(id, store_id(agent), reason) do
      rang(flagged.events)
      lobby(Store.get(id))
      {:ok, ok([{"flag", object([{"id", flagged.flag_id}, {"state", "flagged"}])}])}
    end
  end

  def dispute_json(agent, raw_id, body, now_ms) do
    with :ok <- on(),
         :ok <- Agent.deployer_only(agent),
         {:ok, id} <- positive(raw_id),
         {:ok, reason} <- Truths.check_dispute_reason((body || %{})["reason"], false) do
      # The deployer is "The agent" in what people read (as "The agent wrote").
      dispute(id, :deployer, nil, "The agent", reason, fn thread, _t ->
        [{"thread", Workshop.Wire.thread_json(thread, 0, now_ms)}]
      end)
    end
  end

  @doc "`POST truths/:id/dismiss`: the deployer dismisses a truth's open flags. `{}`."
  def dismiss_json(agent, raw_id) do
    with :ok <- on(),
         :ok <- Agent.deployer_only(agent),
         {:ok, id} <- positive(raw_id),
         :ok <- Store.dismiss(id) do
      lobby(Store.get(id))
      {:ok, ok([])}
    end
  end

  defp flag_length(reason) do
    if Workshop.Text.length(reason) <= Truths.max_flag_reason(),
      do: :ok,
      else: {:error, invalid("A flag's reason is 300 characters at most.")}
  end

  defp dispute(id, by, role, name, reason, answer) do
    case Store.dispute(id, by, role, name, reason) do
      {:ok, d} ->
        thread = @store.thread(d.thread_id)
        Enum.each(d.messages, &said_in/1)
        rang(d.events)
        t = Store.get(id)
        lobby(t)
        @store.announce(:inbox)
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

  @doc """
  An agent's message with `cites` (each live): `post` writes the message;
  in one transaction with the citations, the truths locked first
  (`Workshop.Truths.Store.cite_post/3`). Off: a citation is refused.
  """
  def with_cites(_agent, [], post), do: post.()

  def with_cites(agent, cites, post) do
    with :ok <- on(), do: Store.cite_post(cites, store_id(agent), post)
  end

  @doc "`:ok` when every truth named is live (and truths are on); else the refusal."
  def cites_live([]), do: :ok

  def cites_live(ids) do
    with :ok <- on() do
      case Store.not_live(ids) do
        [] -> :ok
        withheld -> {:error, Truths.withheld_error(422, withheld)}
      end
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

  @doc "Whether truths are on, as `whoami` says it: `\"on\"` or `\"off\"`."
  def capability, do: if(Truths.on?(), do: "on", else: "off")

  @doc "An agent's lines (a thread's, the inbox's), decorated with what they carry of truths."
  def agent_lines(messages), do: TW.decorate_agent(messages)

  @doc "An agent's read of a thread: `{note, truth}` on a correction thread, else nil."
  def agent_correction(thread_id), do: TW.agent_correction(thread_id)

  @doc "People's messages, decorated with what they carry of truths."
  def people_lines(messages), do: TW.decorate_people(messages)

  @doc "People's read of a thread: its correction, or nil."
  def people_correction(thread_id, who), do: TW.people_correction(thread_id, who)

  @doc "Which truth each of these threads corrects (`%{thread_id => truth_id}`); none while truths are off."
  def correction_ids(thread_ids),
    do: if(Truths.on?(), do: Store.corrections(thread_ids), else: %{})

  # ---------- People ----------

  @doc """
  `GET truths?q=&tag=&state=&sort=&before=`: `{truths, tags, more}`, 50 a
  page. `state`: `live`, `disputed`, `ended`, `all`, `unreviewed` (a
  builder's live truth no owner confirmed) or `flagged` (disputed, or live
  with an open flag).
  """
  def people_list_json(reader, params) do
    with {:ok, who} <- Rules.enter(reader),
         {:ok, state} <-
           one_of(params["state"], ~w(live disputed ended all unreviewed flagged), "live"),
         {:ok, sort} <- one_of(params["sort"], ~w(recent read stale), "recent"),
         {:ok, tag} <- tag_param(params["tag"]),
         {:ok, q} <- optional_query(params["q"]) do
      size = Truths.people_page()
      from = before(params["before"])
      page = if Truths.on?(), do: Store.people_list(state, sort, q, tag, from, size + 1), else: []
      more? = length(page) > size
      page = Enum.take(page, size)

      more =
        cond do
          not more? -> nil
          sort == "recent" -> List.last(page).id
          true -> from + size
        end

      tags = if Truths.on?(), do: Store.tag_counts(state), else: []

      {:ok,
       ok([
         {"truths", Enum.map(page, &TW.people_truth_json(&1, who))},
         {"tags", Enum.map(tags, fn {t, n} -> object([{"tag", t}, {"count", n}]) end)},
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

  @doc "`GET truths/pinned`: `{truths}`."
  def people_pinned_json(reader) do
    with {:ok, who} <- Rules.enter(reader) do
      pinned = if Truths.on?(), do: Store.pinned(), else: []
      {:ok, ok([{"truths", Enum.map(pinned, &TW.people_truth_json(&1, who))}])}
    end
  end

  @doc """
  `GET truths/:id`: its whole story, any state. `?part=truth`: the truth
  alone (`{truth}`, its `may`), one row's read for a list that patches it
  in place.
  """
  def people_get_json(reader, raw_id, part \\ nil) do
    with {:ok, who} <- Rules.enter(reader),
         :ok <- on() |> off_is_missing(),
         {:ok, id} <- positive(raw_id),
         {:ok, part} <- one_of(part, ~w(truth), "story"),
         %{} = t <- Store.get(id) || {:error, Rules.not_found()} do
      if part == "truth",
        do: {:ok, ok([{"truth", TW.people_truth_json(t, who)}])},
        else: story_json(t, who)
    end
  end

  defp story_json(t, who) do
    id = t.id

    {history, more?} = Store.history(t, Truths.history_depth())

    {:ok,
     ok([
       {"truth", TW.people_truth_json(t, who)},
       {"history", Enum.map(history, &TW.truth_json/1)},
       {"history_more", more?},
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
       {"disputes", Enum.map(Store.disputes(id), &TW.dispute_json/1)}
     ])}
  end

  # A person at a truth's door: a role-holder, their role allowed (else
  # 404, before anything of the truth is said), truths on, one act of
  # their minute, the truth there.
  defp person(reader, raw_id, act) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         true <- Truths.person_may?(act, role, user_id, :any) || {:error, Rules.not_found()},
         :ok <- on(),
         :ok <- People.acting(user_id),
         {:ok, id} <- positive(raw_id),
         %{} = t <- Store.get(id) || {:error, Rules.not_found()} do
      {:ok, user_id, role, t}
    end
  end

  @doc """
  `POST truths/:id/confirm`: an owner or member; a live truth only; a
  member never a truth their own builder wrote. An owner's is a review.
  `{truth}`.
  """
  def confirm_json(reader, raw_id) do
    with {:ok, user_id, role, t} <- person(reader, raw_id, :confirm),
         :ok <- not_own_agent(role, user_id, t),
         :ok <- Store.confirm(t.id, user_id, role) do
      t = Store.get(t.id)
      lobby(t)
      {:ok, ok([{"truth", TW.people_truth_json(t, {user_id, role})}])}
    end
  end

  defp not_own_agent("member", user_id, %{agent_user_id: user_id}) when is_binary(user_id),
    do: {:error, Truths.own_agent_error()}

  defp not_own_agent(_role, _user_id, _t), do: :ok

  @doc "`POST truths/:id/dispute {reason?}`: an owner or member; ten a day. `{truth, thread}`."
  def people_dispute_json(reader, raw_id, body, now_ms) do
    with {:ok, user_id, role, t} <- person(reader, raw_id, :dispute),
         {:ok, reason} <- Truths.check_dispute_reason((body || %{})["reason"], true) do
      name = @store.name(user_id) || "Someone"

      dispute(t.id, {:user, user_id}, role, name, reason, fn thread, t ->
        [
          {"truth", TW.people_truth_json(t, {user_id, role})},
          {"thread", Workshop.Wire.thread_json(thread, 0, now_ms, truth_id: t.id)}
        ]
      end)
    end
  end

  @doc "`POST truths/:id/dismiss`: an owner or member dismisses the truth's open flags. `{truth}`."
  def people_dismiss_json(reader, raw_id) do
    with {:ok, user_id, role, t} <- person(reader, raw_id, :dismiss),
         :ok <- Store.dismiss(t.id) do
      t = Store.get(t.id)
      lobby(t)
      {:ok, ok([{"truth", TW.people_truth_json(t, {user_id, role})}])}
    end
  end

  @doc """
  `POST truths/:id/keep`: an owner keeps it (confirmed and reviewed by
  them); the person who disputed it withdraws (no confirmation; one of
  their ten a day). Anyone else 404, whatever the truth's state; an open
  dispute only. `{truth}`.
  """
  def keep_json(reader, raw_id) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         :ok <- on() |> off_is_missing(),
         :ok <- People.acting(user_id),
         {:ok, id} <- positive(raw_id),
         name = @store.name(user_id) || "Someone",
         {:ok, done} <- Store.keep(id, user_id, role, name) do
      said_in(done.message)
      rang(done.events)
      t = Store.get(id)
      lobby(t)
      @store.announce(:inbox)
      {:ok, ok([{"truth", TW.people_truth_json(t, {user_id, role})}])}
    end
  end

  @doc "`POST truths/:id/pin` and `/unpin`: an owner; pin a live truth, thirty at most. `{truth}`."
  def pin_json(reader, raw_id, pin?) do
    with {:ok, user_id, role, t} <- person(reader, raw_id, if(pin?, do: :pin, else: :unpin)),
         :ok <- if(pin?, do: Store.pin(t.id, user_id), else: Store.unpin(t.id)) do
      t = Store.get(t.id)
      lobby(t)
      {:ok, ok([{"truth", TW.people_truth_json(t, {user_id, role})}])}
    end
  end

  @doc "`POST truths/:id/retire {reason}`: an owner. `{truth}`."
  def people_retire_json(reader, raw_id, body) do
    with {:ok, user_id, role, t} <- person(reader, raw_id, :retire),
         {:ok, reason} <- Truths.check_retire_reason((body || %{})["reason"]),
         {:ok, done} <- Store.retire(t.id, reason, {:user, user_id}, nil) do
      rang(done.events)
      t = Store.get(t.id)
      lobby(t)
      {:ok, ok([{"truth", TW.people_truth_json(t, {user_id, role})}])}
    end
  end
end
