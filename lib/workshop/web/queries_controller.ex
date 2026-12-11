defmodule Workshop.Web.QueriesController do
  @moduledoc """
  Saved queries' doors (docs/workshop.md, "Queries"): people's under
  `path` and the agent's under `<path>/agent` (both kinds). Every decision
  is `Workshop.Handlers.Queries`'s.
  """
  use Phoenix.Controller, formats: [:json]

  import Workshop.Web.Reply

  alias Workshop.Handlers.Queries

  defp who(conn) do
    case conn.private[:workshop_agent] do
      nil -> Queries.person(Workshop.Config.host().reader(conn))
      agent -> Queries.agent(agent)
    end
  end

  def list(conn, _params), do: reply(conn, Queries.list_json(who(conn)))
  def show(conn, %{"name" => n} = p), do: reply(conn, Queries.get_json(who(conn), n, p["v"]))

  def history(conn, %{"name" => n} = p),
    do: reply(conn, Queries.history_json(who(conn), n, p["before"]))

  def docs(conn, %{"name" => n}), do: reply(conn, Queries.docs_json(who(conn), n))
  def create(conn, _params), do: reply(conn, Queries.create_json(who(conn), conn.body_params))

  def save(conn, %{"name" => n}),
    do: reply(conn, Queries.save_json(who(conn), n, conn.body_params))

  def restore(conn, %{"name" => n}),
    do: reply(conn, Queries.restore_json(who(conn), n, conn.body_params))

  def delete(conn, %{"name" => n}),
    do: reply(conn, Queries.delete_json(who(conn), n, conn.body_params, true))

  def undelete(conn, %{"name" => n}),
    do: reply(conn, Queries.delete_json(who(conn), n, conn.body_params, false))

  def run(conn, %{"name" => n}), do: reply(conn, Queries.run_json(who(conn), n, conn.body_params))
end
