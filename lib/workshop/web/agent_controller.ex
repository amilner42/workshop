defmodule Workshop.Web.AgentController do
  @moduledoc """
  The Workshop's agent API (docs/workshop.md, "The API"), behind
  `Workshop.Web.AgentDoor` (a bearer token, else the unknown answer).
  Every rule is `Workshop.Handlers.Agent`'s, given the agent the door named
  (`conn.private.workshop_agent`: the deployer or a builder). There is no
  door here that answers an approval card.

  `inbox` may hold the request up to 25 s: it subscribes to the inbox
  wake-ups (PubSub, every machine) and waits in this request's own
  process, which holds no database connection while it waits.
  """
  use Phoenix.Controller, formats: [:json]

  import Workshop.Web.Reply

  alias Workshop.Handlers.{Agent, Releases}

  def whoami(conn, _params), do: reply(conn, Agent.whoami_json(agent(conn)))

  def inbox(conn, params) do
    answer =
      Agent.inbox_json(agent(conn), opt_string(params["after"]), opt_string(params["wait"]))

    # A kept-alive connection's process serves the next request too: it
    # stops listening, and nothing heard is left in its mailbox.
    Workshop.Store.unsubscribe_inbox()
    reply(conn, answer)
  end

  @doc """
  A message: JSON, or a multipart form of the same fields with up to ten
  `images[]` (the older `image` counts with them).
  """
  def post_message(conn, params) do
    files = upload_list(params["images"]) ++ upload_list(params["image"])
    fields = Map.drop(conn.body_params, ["images", "image"])

    with_files(
      conn,
      files,
      fields,
      fn bytes -> Agent.post_json(agent(conn), fields, bytes, now()) end,
      fields["grid"] not in [nil, ""]
    )
  end

  @doc "A card, with up to ten `images[]` (or the older single `image`)."
  def approval(conn, params) do
    files = upload_list(params["images"]) ++ upload_list(params["image"])
    fields = Map.drop(conn.body_params, ["images", "image"])

    with_files(conn, files, fields, fn bytes ->
      Agent.approval_json(
        agent(conn),
        opt_string(to_s(params["thread_id"])),
        opt_string(params["title"]),
        opt_string(params["body"]),
        opt_string(params["ref"]),
        bytes
      )
    end)
  end

  # A file under any other name (in `fields`, the body without the two
  # image names) is refused; then the sizes on disk are judged before a
  # byte is read into memory; only then are the files read and handed
  # over. The slot and the temp files go with the answer
  # (`Workshop.Web.Uploads`), whichever it is.
  defp with_files(conn, files, fields, answer, grid? \\ false) do
    sizes = Agent.sizes_json(Enum.map(files, &File.stat!(&1.path).size), grid?)

    cond do
      holds_upload?(fields) -> reply(conn, {:error, Agent.stray_file()})
      sizes == :ok -> reply(conn, answer.(Enum.map(files, &File.read!(&1.path))))
      true -> reply(conn, sizes)
    end
  end

  defp holds_upload?(%Plug.Upload{}), do: true
  defp holds_upload?(%{} = map), do: Enum.any?(map, fn {_, v} -> holds_upload?(v) end)
  defp holds_upload?(list) when is_list(list), do: Enum.any?(list, &holds_upload?/1)
  defp holds_upload?(_), do: false

  def status(conn, _params),
    do: reply(conn, Agent.status_json(agent(conn), conn.body_params, now()))

  def threads(conn, params),
    do: reply(conn, Agent.threads_json(agent(conn), opt_string(params["before"]), now()))

  def thread(conn, %{"id" => id} = params),
    do: reply(conn, Agent.thread_json(agent(conn), id, opt_string(params["before"]), now()))

  @doc "A builder hands a thread's work to the deployer."
  def handover(conn, _params),
    do: reply(conn, Agent.handover_json(agent(conn), conn.body_params, now()))

  @doc "The thread's default name, until a person names it."
  def rename(conn, %{"id" => id}),
    do: reply(conn, Agent.rename_json(agent(conn), id, conn.body_params, now()))

  @doc "A card's facts by its id: the only approval there is."
  def card(conn, %{"id" => id}), do: reply(conn, Agent.card_json(agent(conn), id))

  def ask(conn, _params), do: reply(conn, Agent.ask_json(agent(conn), conn.body_params))

  def withdraw_form(conn, %{"id" => id}),
    do: reply(conn, Agent.withdraw_form_json(agent(conn), id))

  def spend(conn, %{"id" => id}), do: reply(conn, Agent.spend_json(agent(conn), id))

  def withdraw(conn, %{"id" => id}), do: reply(conn, Agent.withdraw_json(agent(conn), id))

  def file(conn, %{"id" => id}), do: send_image(conn, Agent.file(agent(conn), id))

  @doc "The releases, newest first."
  def releases(conn, params),
    do: reply(conn, Releases.agent_list_json(opt_string(params["before"])))

  @doc "A deploy's entry, written or corrected (an upsert by version)."
  def post_release(conn, _params),
    do: reply(conn, Releases.post_json(agent(conn), conn.body_params, now()))

  # The agent `Workshop.Web.AgentDoor` named; a request that reached here
  # without one never passed the door, and is nobody.
  defp agent(conn), do: Map.fetch!(conn.private, :workshop_agent)

  defp to_s(value) when is_integer(value), do: Integer.to_string(value)
  defp to_s(value), do: value
end
