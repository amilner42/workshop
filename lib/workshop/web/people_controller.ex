defmodule Workshop.Web.PeopleController do
  @moduledoc """
  The Workshop's doors for people (docs/workshop.md, "The API"). Every
  decision is `Workshop.Handlers.People`'s (and `Workshop.Handlers.Releases`'
  for the page of releases); this hands it the reader the host names, the
  path, the body and the uploads' bytes, and writes the answer.
  """
  use Phoenix.Controller, formats: [:json]

  import Workshop.Web.Reply

  alias Workshop.Handlers.{MyAgent, People, Releases, Telegram}

  defp reader(conn), do: Workshop.Config.host().reader(conn)

  def index(conn, %{"archived" => "1"} = params) do
    reply(conn, People.archived_json(reader(conn), opt_string(params["before"]), now()))
  end

  def index(conn, %{"archived" => "all"} = params) do
    reply(conn, People.all_json(reader(conn), opt_string(params["before"]), now()))
  end

  def index(conn, params) do
    reply(conn, People.threads_json(reader(conn), opt_string(params["before"]), now()))
  end

  def show(conn, %{"id" => id} = params) do
    reply(conn, People.thread_json(reader(conn), id, opt_string(params["before"]), now()))
  end

  def releases(conn, params) do
    reply(conn, Releases.list_json(reader(conn), opt_string(params["before"])))
  end

  def create(conn, params), do: post(conn, nil, params)

  def post_message(conn, %{"id" => id} = params), do: post(conn, id, params)

  defp post(conn, thread, params) do
    files = upload_list(params["images"])

    # The sizes on disk are judged before a byte is read into memory.
    case People.sizes_json(Enum.map(files, &File.stat!(&1.path).size)) do
      :ok ->
        reply(
          conn,
          People.post_json(
            reader(conn),
            thread,
            string(params["text"]),
            opt_string(params["title"]),
            opt_string(params["client_ref"]),
            Enum.map(files, &File.read!(&1.path)),
            now()
          )
        )

      {:error, error} ->
        error(conn, error)
    end
  end

  def rename(conn, %{"id" => id}),
    do: reply(conn, People.rename_json(reader(conn), id, conn.body_params, now()))

  def archive(conn, %{"id" => id}), do: reply(conn, People.archive_json(reader(conn), id))

  def unarchive(conn, %{"id" => id}),
    do: reply(conn, People.unarchive_json(reader(conn), id, now()))

  def pin(conn, %{"id" => id}), do: reply(conn, People.pin_json(reader(conn), id, true))
  def unpin(conn, %{"id" => id}), do: reply(conn, People.pin_json(reader(conn), id, false))

  def answer_form(conn, %{"id" => id, "form_id" => form_id}),
    do: reply(conn, People.answer_form_json(reader(conn), id, form_id, conn.body_params))

  def read(conn, %{"id" => id}),
    do: reply(conn, People.read_json(reader(conn), id, conn.body_params))

  def answer(conn, %{"id" => id}),
    do: reply(conn, People.answer_json(reader(conn), id, conn.body_params))

  def react(conn, %{"id" => id}),
    do: reply(conn, People.react_json(reader(conn), id, conn.body_params))

  # My agent (`Workshop.Handlers.MyAgent`): the panel and its acts, and
  # moving a thread. The token is only ever in the answers of `mine` and
  # `reveal`, sent `private, no-store` like every answer here.
  def agents(conn, _params), do: reply(conn, MyAgent.panel_json(reader(conn), now()))
  def agent_mine(conn, _params), do: reply(conn, MyAgent.mine_json(reader(conn)))
  def agent_ask(conn, _params), do: reply(conn, MyAgent.ask_json(reader(conn)))

  def agent_approve(conn, %{"id" => id}),
    do: reply(conn, MyAgent.decide_json(reader(conn), id, "approved"))

  def agent_decline(conn, %{"id" => id}),
    do: reply(conn, MyAgent.decide_json(reader(conn), id, "declined"))

  def agent_cancel(conn, %{"id" => id}), do: reply(conn, MyAgent.cancel_json(reader(conn), id))

  def agent_reveal(conn, _params), do: reply(conn, MyAgent.reveal_json(reader(conn)))
  def agent_revoke_mine(conn, _params), do: reply(conn, MyAgent.revoke_mine_json(reader(conn)))
  def agent_revoke(conn, %{"id" => id}), do: reply(conn, MyAgent.revoke_json(reader(conn), id))

  def agent_route(conn, _params),
    do: reply(conn, MyAgent.route_json(reader(conn), conn.body_params))

  def move(conn, %{"id" => id}),
    do: reply(conn, MyAgent.move_json(reader(conn), id, conn.body_params, now()))

  # An owner's Telegram (`Workshop.Handlers.Telegram`). The bot token is
  # taken out of the conn before anything else runs, so nothing that
  # reports on the conn (an error page, a host's error reporter) holds it.
  def telegram(conn, _params), do: reply(conn, Telegram.panel_json(reader(conn)))

  def telegram_token(conn, _params) do
    token =
      case conn.body_params do
        %{"token" => token} when is_binary(token) -> token
        _ -> nil
      end

    conn = %{
      conn
      | body_params: %{"token" => "[FILTERED]"},
        params: Map.put(conn.params, "token", "[FILTERED]")
    }

    reply(conn, Telegram.connect_json(reader(conn), %{"token" => token}))
  end

  def telegram_code(conn, _params), do: reply(conn, Telegram.code_json(reader(conn)))
  def telegram_check(conn, _params), do: reply(conn, Telegram.check_json(reader(conn)))

  def telegram_settings(conn, _params),
    do: reply(conn, Telegram.settings_json(reader(conn), conn.body_params))

  def telegram_remove(conn, _params), do: reply(conn, Telegram.remove_json(reader(conn)))

  def file(conn, %{"id" => id}), do: send_image(conn, People.file(reader(conn), id))

  def bell(conn, params),
    do: reply(conn, People.bell_json(reader(conn), opt_string(params["before"])))

  def bell_read(conn, _params),
    do: reply(conn, People.bell_read_json(reader(conn), conn.body_params))
end
