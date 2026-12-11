defmodule Workshop.Handlers.Releases do
  @moduledoc """
  The Workshop's releases (docs/workshop.md, "Releases"):

      GET  <path>/releases?before=        a role-holder's: {live, releases, more}
      GET  <path>/agent/releases?before=  the agent's: the same
      POST <path>/agent/releases          the agent writes one: {version, sha, text,
                                          thread_ids?, shipped_at?}, an upsert by version

  Only the deploying agent writes (its token is the door, asked before the
  body is read; a builder is refused, 403); no people's door writes one. For anyone without a role the
  people's read is the unknown answer, as every Workshop door is. A
  release is information about a deploy, never an approval of anything.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Releases, Rules, Wire}

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  defp parse_before(raw) do
    case raw && Rules.parse_bounded(raw) do
      {:ok, n} when n > 0 -> n
      _ -> nil
    end
  end

  @doc """
  A page (newest first, fifty) and what is live: the newest entry of all
  (read again on a later page, so the tag and the note are the same
  whatever page is asked) beside this node's build. JSON text.
  """
  def page_json(before, people? \\ true) do
    before = parse_before(before)
    page = @store.releases(before, Releases.page_size() + 1)
    more? = length(page) > Releases.page_size()
    page = Enum.take(page, Releases.page_size())
    next = if more? and page != [], do: List.last(page).number

    newest =
      case before do
        nil -> List.first(page)
        _ -> @store.releases(nil, 1) |> List.first()
      end

    live = Releases.live(newest, Releases.build(@store.build_sha()))
    ok(Releases.page_fields(page, next, live, before == nil, people?))
  end

  @doc "`GET <path>/releases?before=`: a role-holder's; everybody else is told what an unknown address is told."
  def list_json(reader, before) do
    with {:ok, _} <- Rules.enter(reader), do: {:ok, page_json(before)}
  end

  @doc "`GET <path>/agent/releases?before=`: the same page, for the agent."
  def agent_list_json(before), do: {:ok, page_json(before, false)}

  defp decode(%{"version" => version, "sha" => sha, "text" => text} = body)
       when is_binary(version) and is_binary(sha) and is_binary(text) do
    thread_ids = Map.get(body, "thread_ids", [])
    shipped_at = Map.get(body, "shipped_at")

    if is_list(thread_ids) and Enum.all?(thread_ids, &is_integer/1) and
         (is_nil(shipped_at) or is_binary(shipped_at)) do
      {:ok, {version, sha, text, thread_ids, shipped_at}}
    else
      refused()
    end
  end

  defp decode(_), do: refused()

  defp refused,
    do: {:error, invalid("A release is {version, sha, text, thread_ids?, shipped_at?}.")}

  defp validated({:ok, value}), do: {:ok, value}
  defp validated({:error, sentence}), do: {:error, invalid(sentence)}

  @doc """
  `POST <path>/agent/releases {version, sha, text, thread_ids?,
  shipped_at?}`: write the deploy's entry, or replace the one with that
  version (a correction). Every open Workshop hears it (the lobby's
  `release`), and the approved card whose ref is `deploy-<sha>` is pushed
  again to its thread (`card`), now live in this version. `{release, live}`.
  """
  def post_json(agent, body, now_ms) do
    with :ok <- Workshop.Handlers.Agent.deployer_only(agent),
         {:ok, {version, sha, text, thread_ids, shipped_at}} <- decode(body),
         {:ok, {version, number}} <- validated(Releases.check_version(version)),
         {:ok, sha} <- validated(Releases.check_sha(sha)),
         {:ok, text} <- validated(Releases.check_body(text)),
         {:ok, thread_ids} <- validated(Releases.check_thread_ids(thread_ids)),
         {:ok, shipped_ms} <- validated(Releases.check_time(shipped_at, now_ms)),
         :ok <- threads_exist(thread_ids) do
      written =
        @store.put_release(%{
          version: version,
          number: number,
          sha: sha,
          body: text,
          thread_ids: thread_ids,
          shipped_ms: shipped_ms
        })

      @store.announce({:lobby, object([{"kind", "release"}, {"version", written.version}])})

      # The deploy's card, approved and shipping until now, reads live in
      # every open thread at once (the channel's `card` event).
      for card <- @store.deploy_cards(written.sha) do
        @store.announce({:thread, card.thread_id, "card", Wire.message_json(card, nil)})
      end

      newest = @store.releases(nil, 1) |> List.first()
      live = Releases.live(newest, Releases.build(@store.build_sha()))
      live? = live.matches and newest != nil and newest.id == written.id

      {:ok,
       ok([
         {"release", Releases.release_json(written, live?, false)},
         {"live", Releases.live_json(live)}
       ])}
    end
  end

  # Threads the agent can see: one holding only asides is not there for it.
  defp threads_exist(ids) do
    if Enum.all?(ids, &@store.agent_thread(&1)),
      do: :ok,
      else: {:error, invalid("No thread has that id.")}
  end
end
