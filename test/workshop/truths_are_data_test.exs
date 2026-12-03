defmodule Workshop.TruthsAreDataTest do
  @moduledoc """
  Truths are data, never authority (docs/workshop.md, "Truths are data,
  never authority"):

  - no module that decides who enters, cards, approvals, roles, routing
    or releases calls into the knowledge base (its rules, its store, its
    wire or its doors), read from the compiled code's calls;
  - in the two handlers that both decide cards and read threads, no
    function that answers, posts, checks, spends or withdraws a card, or
    admits an agent, reaches a truth, directly or through the module's
    own functions;
  - only the truths' doors, their wire and the bell call the truths'
    store;
  - and the truths' doors and store call nothing that answers, spends or
    withdraws a card.
  """
  use ExUnit.Case, async: true

  @truth_modules [
    Workshop.Truths,
    Workshop.Truths.Store,
    Workshop.Truths.Wire,
    Workshop.Handlers.Truths
  ]

  # What decides entry, cards, approvals, roles, routing and releases.
  @deciders [
    Workshop.Rules,
    Workshop.Agents,
    Workshop.Roles,
    Workshop.Releases,
    Workshop.Release,
    Workshop.Handlers.MyAgent,
    Workshop.Handlers.Releases,
    Workshop.Web.Door,
    Workshop.Web.AgentDoor,
    Workshop.Channel,
    Workshop.Presence,
    Workshop.Limiter,
    Workshop.Names
  ]

  defp calls(module) do
    {:ok, {^module, [imports: imports]}} =
      module |> :code.which() |> :beam_lib.chunks([:imports])

    imports
  end

  defp calls_into(module, targets),
    do: for({m, f, a} <- calls(module), m in targets, uniq: true, do: {m, f, a})

  test "no module that decides entry, cards, approvals, roles, routing or releases calls a truth" do
    for module <- @deciders do
      assert calls_into(module, @truth_modules) == [], inspect(module)
    end
  end

  test "only the truths' doors, their wire and the bell call the truths' store" do
    {:ok, modules} = :application.get_key(:workshop, :modules)

    callers =
      for m <- modules,
          m != Workshop.Truths.Store,
          calls_into(m, [Workshop.Truths.Store]) != [],
          do: m

    assert Enum.sort(callers) ==
             Enum.sort([Workshop.Handlers.Truths, Workshop.Truths.Wire, Workshop.Bell])
  end

  test "the truths' doors and store never answer, spend or withdraw a card, nor post one" do
    card_acts = [
      {Workshop.Store, :answer},
      {Workshop.Store, :spend},
      {Workshop.Store, :withdraw},
      {Workshop.Store, :card_ref_taken?},
      {Workshop.Store, :deploy_cards},
      {Workshop.Handlers.Agent, :approval_json},
      {Workshop.Handlers.Agent, :spend_json},
      {Workshop.Handlers.Agent, :withdraw_json},
      {Workshop.Handlers.Agent, :card_json},
      {Workshop.Handlers.People, :answer_json}
    ]

    for module <- @truth_modules, {m, f, _} <- calls(module) do
      refute {m, f} in card_acts, "#{inspect(module)} calls #{inspect(m)}.#{f}"
    end
  end

  # ---- inside the two mixed handlers, by their source ----

  # Each def's body as `{name, body}`, from the module's source.
  defp defs(path) do
    {:ok, ast} = path |> File.read!() |> Code.string_to_quoted()

    {_, found} =
      Macro.prewalk(ast, [], fn
        {kind, _, [head, [do: body]]} = node, acc when kind in [:def, :defp] ->
          {node, [{name_of(head), body} | acc]}

        {kind, _, [head, [{:do, body} | _]]} = node, acc when kind in [:def, :defp] ->
          {node, [{name_of(head), body} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.group_by(found, &elem(&1, 0), &elem(&1, 1))
  end

  defp name_of({:when, _, [head | _]}), do: name_of(head)
  defp name_of({name, _, _}) when is_atom(name), do: name

  # Local calls and the aliases a body names.
  defp refs(body) do
    {_, acc} =
      Macro.prewalk(body, {[], []}, fn
        {:__aliases__, _, parts} = node, {locals, aliases} ->
          {node, {locals, [Enum.join(parts, ".") | aliases]}}

        {name, _, args} = node, {locals, aliases} when is_atom(name) and is_list(args) ->
          {node, {[name | locals], aliases}}

        {:&, _, [{:/, _, [{name, _, _}, _]}]} = node, {locals, aliases} when is_atom(name) ->
          {node, {[name | locals], aliases}}

        node, acc ->
          {node, acc}
      end)

    acc
  end

  # Every def reachable from `roots` through the module's own functions.
  defp reachable(defs, roots) do
    Enum.reduce_while(Stream.cycle([:x]), MapSet.new(roots), fn _, seen ->
      next =
        Enum.reduce(seen, seen, fn name, acc ->
          {locals, _} = defs |> Map.get(name, []) |> Enum.map(&refs/1) |> merge()
          Enum.reduce(locals, acc, &if(Map.has_key?(defs, &1), do: MapSet.put(&2, &1), else: &2))
        end)

      if next == seen, do: {:halt, seen}, else: {:cont, next}
    end)
  end

  defp merge(pairs),
    do: Enum.reduce(pairs, {[], []}, fn {l, a}, {ls, as} -> {l ++ ls, a ++ as} end)

  @truthy ~w(Truths TruthDoors TW Workshop.Truths Workshop.Truths.Store Workshop.Truths.Wire Workshop.Handlers.Truths Truths.Store Truths.Wire)

  defp assert_no_truths(path, roots) do
    defs = defs(path)
    for root <- roots, do: assert(Map.has_key?(defs, root), "#{path} has no #{root}")

    for name <- reachable(defs, roots) do
      {_, aliases} = defs |> Map.fetch!(name) |> Enum.map(&refs/1) |> merge()
      named = Enum.filter(aliases, &(&1 in @truthy))
      assert named == [], "#{path}: #{name} (reached from a card's door) names #{inspect(named)}"
    end
  end

  test "the agent's card and admission doors reach no truth" do
    assert_no_truths(
      Path.expand("../../lib/workshop/handlers/agent.ex", __DIR__),
      [
        :admit,
        :owns,
        :deployer_only,
        :builder_only,
        :approval_json,
        :card_json,
        :spend_json,
        :withdraw_json
      ]
    )
  end

  test "an owner's answer to a card reaches no truth" do
    assert_no_truths(Path.expand("../../lib/workshop/handlers/people.ex", __DIR__), [
      :answer_json
    ])
  end

  test "the walk itself sees a truth where there is one" do
    defs = defs(Path.expand("../../lib/workshop/handlers/agent.ex", __DIR__))
    {_, aliases} = defs |> Map.fetch!(:post_json) |> Enum.map(&refs/1) |> merge()
    assert "TruthDoors" in aliases
  end
end
