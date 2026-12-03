defmodule Workshop.Truths.Wire do
  @moduledoc """
  Truths on the wire (docs/workshop.md, "Truths", "Attribution", the
  wires): a truth, a one-liner, a pointer, a history entry, and what a
  message and a thread carry of truths, for people and for agents. Every
  shape says who wrote the truth (`author`) and who last confirmed it
  (`confirmed`). For an agent every truth in hand passes
  `Workshop.Truths.agent_may_read?/2` before its words are written.
  """

  import Workshop.Json, only: [object: 1]

  alias Workshop.Truths
  alias Workshop.Truths.Store

  @day_ms 86_400_000

  defp now_ms, do: System.system_time(:millisecond)

  @doc "Who wrote a truth: `{kind: deployer|builder|seed, agent_id, name}`."
  def author_json(t) do
    # The kind as stored when it was written, never derived from the agent
    # row (which may be gone): a builder's name from its stored person.
    {kind, name} =
      case t.author_kind do
        "seed" -> {"seed", "Starter"}
        "builder" -> {"builder", t.agent_name || "Someone's agent"}
        _ -> {"deployer", Workshop.Store.agent_label()}
      end

    object([{"kind", kind}, {"agent_id", t.agent_id}, {"name", name}])
  end

  @doc """
  Who last confirmed it: the newest owner's (a review) when there is one,
  else the newest member's: `{days, by_role}`; null when nobody has.
  """
  def confirmed_json(t) do
    cond do
      t.reviewed_ms -> object([{"days", days(t.reviewed_ms)}, {"by_role", "owner"}])
      t.confirmed_ms -> object([{"days", days(t.confirmed_ms)}, {"by_role", t.confirmed_role}])
      true -> nil
    end
  end

  @doc "Whether an owner has confirmed it."
  def reviewed?(t), do: t.reviewed_ms != nil

  defp days(ms), do: max(div(now_ms() - ms, @day_ms), 0)

  defp person_json(nil), do: nil
  defp person_json(%{id: id, name: name}), do: object([{"id", id}, {"name", name}])

  defp confirmer_json(nil), do: nil

  defp confirmer_json(%{id: id, name: name, role: role}),
    do: object([{"id", id}, {"name", name}, {"role", role}])

  defp flag_json(f) do
    object([
      {"id", f.id},
      {"by", object([{"kind", "builder"}, {"agent_id", f.agent_id}, {"name", f.name}])},
      {"reason", f.reason},
      {"at_ms", f.at_ms}
    ])
  end

  @doc """
  A truth in full: for `:people` (the default) with its flags' reasons and
  who asked; for an `:agent` (only one it may read) its flags as `{count,
  by}` only, never a reason, and nothing of who asked.
  """
  def truth_json(t, audience \\ :people)

  def truth_json(t, :agent) do
    object([
      {"id", t.id},
      {"line", t.line},
      {"use_when", t.use_when},
      {"body", t.body},
      {"state", t.state},
      {"tags", t.tags},
      {"pinned", t.pinned},
      {"author", author_json(t)},
      {"confirmed", confirmed_json(t)},
      {"reviewed", reviewed?(t)},
      {"thread_id", t.thread_id},
      {"message_id", t.message_id},
      {"created_at_ms", t.created_ms},
      {"confirmed_at_ms", t.confirmed_ms},
      {"replaces", t.replaces},
      {"replaced_by", t.replaced_by},
      {"ended_at_ms", t.ended_ms},
      {"retired_reason", t.retired_reason},
      {"flags",
       object([
         {"count", length(t.flags)},
         {"by",
          Enum.map(t.flags, fn f ->
            object([{"kind", "builder"}, {"agent_id", f.agent_id}, {"name", f.name}])
          end)}
       ])},
      {"reads", reads_json(t)}
    ])
  end

  def truth_json(t, :people) do
    object([
      {"id", t.id},
      {"line", t.line},
      {"use_when", t.use_when},
      {"body", t.body},
      {"state", t.state},
      {"tags", t.tags},
      {"pinned", t.pinned},
      {"author", author_json(t)},
      {"confirmed", confirmed_json(t)},
      {"reviewed", reviewed?(t)},
      # Shown as "asked in a message by", never as an endorsement.
      {"asked_in",
       t.asked_by &&
         object([{"message_id", t.asked_message_id}, {"by", person_json(t.asked_by)}])},
      {"thread_id", t.thread_id},
      {"message_id", t.message_id},
      {"created_at_ms", t.created_ms},
      {"confirmed_at_ms", t.confirmed_ms},
      {"confirmed_by", confirmer_json(t.confirmed_by)},
      {"replaces", t.replaces},
      {"replaced_by", t.replaced_by},
      {"ended_at_ms", t.ended_ms},
      {"retired_reason", t.retired_reason},
      {"flags", Enum.map(t.flags, &flag_json/1)},
      {"reads", reads_json(t)},
      # The open dispute's correction thread (null: none open).
      {"correction_thread_id", if(t.state == "disputed", do: Map.get(t, :correction_thread_id))}
    ])
  end

  @doc """
  A truth for one person (`{user_id, role}`): people's shape and what
  this reader may do with it now (`may`, `Workshop.Truths.people_may/3`).
  """
  def people_truth_json(t, {user_id, role}) do
    %Jason.OrderedObject{values: values} = truth_json(t, :people)
    may = Truths.people_may(t, user_id, role)

    object(
      values ++
        [
          {"may",
           object(
             for k <- [:confirm, :dispute, :dismiss, :keep, :withdraw, :pin, :unpin, :retire],
                 do: {Atom.to_string(k), Map.fetch!(may, k)}
           )}
        ]
    )
  end

  defp reads_json(t) do
    object([
      {"cites", t.reads.cites},
      {"builder_cites", t.reads.builder_cites},
      {"gets", t.reads.gets},
      {"finds", t.reads.finds},
      {"boots", t.reads.boots}
    ])
  end

  @doc """
  A truth as an agent receives it: in full when it may read it (in the
  thread `thread_id`, nil for none); else by id, state and author alone.
  """
  def agent_truth_json(t, thread_id \\ nil) do
    if Truths.agent_may_read?(t, thread_id), do: truth_json(t, :agent), else: history_json(t)
  end

  @doc """
  A truth in full as an agent's search or list gives it, marked
  `unreviewed`: true for a builder's truth no owner has reviewed.
  """
  def found_json(t) do
    %Jason.OrderedObject{values: values} = truth_json(t, :agent)
    object(values ++ [{"unreviewed", Truths.unreviewed?(t)}])
  end

  @doc "A truth in full, marked `disputed: true` (a correction thread's read, for its agent)."
  def disputed_json(t) do
    %Jason.OrderedObject{values: values} = truth_json(t, :agent)
    object(values ++ [{"disputed", t.state == "disputed"}])
  end

  @doc "A one-liner: `{id, line, use_when, tags, author, confirmed, age_days}`."
  def one_liner_json(t) do
    object([
      {"id", t.id},
      {"line", t.line},
      {"use_when", t.use_when},
      {"tags", t.tags},
      {"author", author_json(t)},
      {"confirmed", confirmed_json(t)},
      {"age_days", days(t.created_ms)}
    ])
  end

  defp by_json(%{kind: kind, agent_id: agent, name: name}),
    do: object([{"kind", kind}, {"agent_id", agent}, {"name", name}])

  @doc """
  A pointer as an agent (`viewer`: a builder's id, nil the deployer)
  reads it: `{id, note, by, line, use_when, author, confirmed}` to a truth
  it may read; `{id, note, by, withheld: true}` to any other, never
  followed. Its note only when the deployer wrote it or the viewer did;
  another builder's note is null.
  """
  def agent_link_json(%{id: id, by: by, truth: t} = link, viewer) do
    note =
      if by.kind == "deployer" or (by.agent_id != nil and by.agent_id == viewer),
        do: link.note

    if t && Truths.agent_may_read?(t, nil),
      do:
        object([
          {"id", id},
          {"note", note},
          {"by", by_json(by)},
          {"line", t.line},
          {"use_when", t.use_when},
          {"author", author_json(t)},
          {"confirmed", confirmed_json(t)}
        ]),
      else: object([{"id", id}, {"note", note}, {"by", by_json(by)}, {"withheld", true}])
  end

  @doc "A pointer as people read it: `{id, note, by, line, state}`."
  def people_link_json(%{id: id, note: note, by: by, truth: t}) do
    object([
      {"id", id},
      {"note", note},
      {"by", by_json(by)},
      {"line", t && t.line},
      {"state", t && t.state}
    ])
  end

  @doc "A truth by id, state and author, never words (an agent's history; a withheld answer)."
  def history_json(t),
    do:
      object([
        {"id", t.id},
        {"state", t.state},
        {"ended_at_ms", t.ended_ms},
        {"author", author_json(t)}
      ])

  @doc """
  A cited truth on people's wire: `{id, line, state, author,
  created_at_ms, confirmed_at_ms, confirmed, reviewed}`.
  """
  def cite_json(t) do
    object([
      {"id", t.id},
      {"line", t.line},
      {"state", t.state},
      {"author", author_json(t)},
      {"created_at_ms", t.created_ms},
      {"confirmed_at_ms", t.confirmed_ms},
      {"confirmed", confirmed_json(t)},
      {"reviewed", reviewed?(t)}
    ])
  end

  @doc """
  People's messages with what they carry of truths: `truth_json` and
  `cites_json`.
  """
  def decorate_people([]), do: []

  def decorate_people(messages) do
    if Truths.on?(),
      do: decorate_people_on(messages),
      else: Enum.map(messages, &(&1 |> Map.put(:truth_json, nil) |> Map.put(:cites_json, [])))
  end

  defp decorate_people_on(messages) do
    of = Store.of_messages(Enum.map(messages, & &1.id))
    held = held(of)

    Enum.map(messages, fn m ->
      %{truth_id: tid, cites: cites} = Map.get(of, m.id, %{truth_id: nil, cites: []})
      t = tid && Map.get(held, tid)

      m
      |> Map.put(:truth_json, t && truth_json(t))
      |> Map.put(:cites_json, for(c <- cites, ct = Map.get(held, c), do: cite_json(ct)))
    end)
  end

  @doc """
  Agents' lines with what they carry of truths: `agent_truth` (`{id, line,
  state, author}`, `line` null unless the agent may read it in that line's
  thread), `agent_cites`, `correction`, and `withheld_text` for a `truth`
  line whose truth it may not read. `Workshop.Wire.agent_message_json/3`
  shows a `truth` line's words only when `withheld_text` is there and nil:
  an undecorated line fails closed.
  """
  def decorate_agent([]), do: []

  def decorate_agent(messages) do
    if Truths.on?(), do: decorate_agent_on(messages), else: Enum.map(messages, &undecorated/1)
  end

  # Truths off: nothing of truths, and a `truth` line fails closed.
  defp undecorated(m) do
    m
    |> Map.put(:agent_truth, nil)
    |> Map.put(:agent_cites, [])
    |> Map.put(:correction, nil)
    |> Map.put(:withheld_text, if(m.kind == "truth", do: Truths.withheld_line(nil)))
  end

  defp decorate_agent_on(messages) do
    of = Store.of_messages(Enum.map(messages, & &1.id))
    held = held(of)
    corrections = Store.corrections(Enum.map(messages, & &1.thread_id))

    Enum.map(messages, fn m ->
      %{truth_id: tid, cites: cites} = Map.get(of, m.id, %{truth_id: nil, cites: []})
      t = tid && Map.get(held, tid)
      readable? = t != nil and Truths.agent_may_read?(t, m.thread_id)

      agent_truth =
        t &&
          object([
            {"id", t.id},
            {"line", if(readable?, do: t.line)},
            {"state", t.state},
            {"author", author_json(t)}
          ])

      correction =
        case Map.get(corrections, m.thread_id) do
          nil -> nil
          truth_id -> object([{"truth_id", truth_id}])
        end

      withheld_text =
        if m.kind == "truth" and not readable?, do: Truths.withheld_line(tid)

      m
      |> Map.put(:agent_truth, agent_truth)
      |> Map.put(:agent_cites, cites)
      |> Map.put(:correction, correction)
      |> Map.put(:withheld_text, withheld_text)
    end)
  end

  defp held(of) do
    of
    |> Map.values()
    |> Enum.flat_map(fn %{truth_id: t, cites: c} -> if(t, do: [t | c], else: c) end)
    |> Store.get_many()
  end

  @doc """
  An agent's read of a thread: on a correction thread `{note, truth}`, the
  truth in full marked `disputed` while the agent may read it there; else
  nil.
  """
  def agent_correction(thread_id) do
    with true <- Truths.on?(),
         truth_id when is_integer(truth_id) <- Map.get(Store.corrections([thread_id]), thread_id),
         %{} = t <- Store.get(truth_id),
         true <- Truths.agent_may_read?(t, thread_id) do
      object([{"note", Truths.note()}, {"truth", disputed_json(t)}])
    else
      _ -> nil
    end
  end

  @doc """
  People's read of a thread: on a correction thread `{truth, dispute,
  links_out, links_in}`, the truth with what this reader (`{user_id,
  role}`) may do.
  """
  def people_correction(thread_id, reader) do
    with true <- Truths.on?(),
         truth_id when is_integer(truth_id) <- Map.get(Store.corrections([thread_id]), thread_id),
         %{} = t <- Store.get(truth_id) do
      dispute = Store.dispute_of_thread(thread_id)

      object([
        {"truth", people_truth_json(t, reader)},
        {"dispute", dispute && dispute_json(dispute)},
        {"links_out", Enum.map(Store.links_out(t.id), &people_link_json/1)},
        {"links_in", Enum.map(Store.links_in(t.id), &people_link_json/1)}
      ])
    else
      _ -> nil
    end
  end

  @doc "A dispute or flag on people's wire."
  def dispute_json(d) do
    opened =
      object(
        [{"kind", d.opened_by.kind}, {"id", d.opened_by.id}, {"name", d.opened_by.name}] ++
          if(Map.has_key?(d.opened_by, :agent_id),
            do: [{"agent_id", d.opened_by.agent_id}],
            else: []
          )
      )

    object([
      {"id", d.id},
      {"state", d.state},
      {"outcome", d.outcome},
      {"thread_id", d.thread_id},
      {"opened_by", opened},
      {"reason", d.reason},
      {"at_ms", d.at_ms},
      {"resolved_at_ms", d.resolved_at_ms}
    ])
  end
end
