defmodule Workshop.Truths.Wire do
  @moduledoc """
  Truths on the wire (docs/workshop.md, "Truths", the wires): a truth, a
  one-liner, a pointer, and what a message and a thread carry of truths,
  for people and for agents. For an agent every truth in hand passes
  `Workshop.Truths.agent_may_read?/2` before its words are written: a
  withheld one is named by id and state only.
  """

  import Workshop.Json, only: [object: 1]

  alias Workshop.Truths
  alias Workshop.Truths.Store

  @day_ms 86_400_000

  @doc "Who wrote a truth: `{kind, agent_id, name}` (a builder's name, else \"Agent\")."
  def author_json(t) do
    name =
      cond do
        t.author_kind == "seed" -> "Starter"
        is_binary(t.agent_name) -> t.agent_name
        true -> Workshop.Store.agent_label()
      end

    object([{"kind", t.author_kind}, {"agent_id", t.agent_id}, {"name", name}])
  end

  defp person_json(nil), do: nil
  defp person_json(%{id: id, name: name}), do: object([{"id", id}, {"name", name}])

  @doc "A truth in full (people's and agents' alike; an agent's only when it may read it)."
  def truth_json(t) do
    object([
      {"id", t.id},
      {"line", t.line},
      {"use_when", t.use_when},
      {"body", t.body},
      {"state", t.state},
      {"tags", t.tags},
      {"pinned", t.pinned},
      {"author", author_json(t)},
      {"asked_by", person_json(t.asked_by)},
      {"thread_id", t.thread_id},
      {"message_id", t.message_id},
      {"created_at_ms", t.created_ms},
      {"confirmed_at_ms", t.confirmed_ms},
      {"confirmed_by", person_json(t.confirmed_by)},
      {"replaces", t.replaces},
      {"replaced_by", t.replaced_by},
      {"ended_at_ms", t.ended_ms},
      {"retired_reason", t.retired_reason},
      {"reads",
       object([
         {"cites", t.reads.cites},
         {"gets", t.reads.gets},
         {"finds", t.reads.finds},
         {"boots", t.reads.boots}
       ])}
    ])
  end

  @doc "A truth in full, marked `disputed: true` (a correction thread's read, for its agent)."
  def disputed_json(t) do
    %Jason.OrderedObject{values: values} = truth_json(t)
    object(values ++ [{"disputed", t.state == "disputed"}])
  end

  @doc "A one-liner for `brief`'s index: `{id, line, use_when, age_days, confirmed_days}`."
  def one_liner_json(o, now_ms) do
    object([
      {"id", o.id},
      {"line", o.line},
      {"use_when", o.use_when},
      {"age_days", days(o.created_ms, now_ms)},
      {"confirmed_days", o.confirmed_ms && days(o.confirmed_ms, now_ms)}
    ])
  end

  defp days(ms, now_ms), do: max(div(now_ms - ms, @day_ms), 0)

  @doc """
  A pointer as an agent reads it: `{id, note, line, use_when}` to a truth
  it may read; `{id, note, withheld: true}` to any other, never followed.
  """
  def agent_link_json(%{id: id, note: note, truth: t}) do
    if t && Truths.agent_may_read?(t, nil),
      do: object([{"id", id}, {"note", note}, {"line", t.line}, {"use_when", t.use_when}]),
      else: object([{"id", id}, {"note", note}, {"withheld", true}])
  end

  @doc "A pointer as people read it: `{id, note, line, state}`."
  def people_link_json(%{id: id, note: note, truth: t}) do
    object([
      {"id", id},
      {"note", note},
      {"line", t && t.line},
      {"state", t && t.state}
    ])
  end

  @doc "An agent's history entry: `{id, state, ended_at_ms}`, never words."
  def agent_history_json(t),
    do: object([{"id", t.id}, {"state", t.state}, {"ended_at_ms", t.ended_ms}])

  @doc "A cited truth on people's wire: `{id, line, state, created_at_ms, confirmed_at_ms}`."
  def cite_json(t) do
    object([
      {"id", t.id},
      {"line", t.line},
      {"state", t.state},
      {"created_at_ms", t.created_ms},
      {"confirmed_at_ms", t.confirmed_ms}
    ])
  end

  @doc """
  People's messages with what they carry of truths: `truth_json` (a
  `truth` or `dispute` line's truth, in full, as it is now) and
  `cites_json` (each cited truth as it is now).
  """
  def decorate_people([]), do: []

  def decorate_people(messages) do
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
  Agents' lines with what they carry of truths: `agent_truth` (`{id,
  line, state}`, `line` null unless the agent may read it in that line's
  thread), `agent_cites` (ids), `correction` (`{truth_id}` on a line in a
  correction thread), and `withheld_text` for a `truth` line whose truth
  the agent may not read (its words would repeat the truth's).
  """
  def decorate_agent([]), do: []

  def decorate_agent(messages) do
    of = Store.of_messages(Enum.map(messages, & &1.id))
    held = held(of)
    corrections = Store.corrections(Enum.map(messages, & &1.thread_id))

    Enum.map(messages, fn m ->
      %{truth_id: tid, cites: cites} = Map.get(of, m.id, %{truth_id: nil, cites: []})
      t = tid && Map.get(held, tid)
      readable? = t != nil and Truths.agent_may_read?(t, m.thread_id)

      agent_truth =
        t &&
          object([{"id", t.id}, {"line", if(readable?, do: t.line)}, {"state", t.state}])

      correction =
        case Map.get(corrections, m.thread_id) do
          nil -> nil
          truth_id -> object([{"truth_id", truth_id}])
        end

      withheld_text =
        if m.kind == "truth" and tid != nil and not readable?, do: Truths.withheld_line(tid)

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
  An agent's read of a thread: on a correction thread `{truth}`, the truth
  in full marked `disputed` while the agent may read it there; else nil.
  """
  def agent_correction(thread_id) do
    with truth_id when is_integer(truth_id) <- Map.get(Store.corrections([thread_id]), thread_id),
         %{} = t <- Store.get(truth_id),
         true <- Truths.agent_may_read?(t, thread_id) do
      object([{"truth", disputed_json(t)}])
    else
      _ -> nil
    end
  end

  @doc """
  People's read of a thread: on a correction thread `{truth, dispute,
  links_out, links_in}`; else nil.
  """
  def people_correction(thread_id) do
    with truth_id when is_integer(truth_id) <- Map.get(Store.corrections([thread_id]), thread_id),
         %{} = t <- Store.get(truth_id) do
      dispute = Store.dispute_of_thread(thread_id)

      object([
        {"truth", truth_json(t)},
        {"dispute",
         dispute &&
           object([
             {"id", dispute.id},
             {"state", dispute.state},
             {"outcome", dispute.outcome},
             {"opened_by", person_json(dispute.opened_by)}
           ])},
        {"links_out", Enum.map(Store.links_out(t.id), &people_link_json/1)},
        {"links_in", Enum.map(Store.links_in(t.id), &people_link_json/1)}
      ])
    else
      _ -> nil
    end
  end
end
