defmodule Workshop.Web.DocsController do
  @moduledoc """
  Docs' doors (docs/workshop.md, "Docs"): people's under `path` (behind
  `Workshop.Web.Door`) and the agent's under `<path>/agent` (behind
  `Workshop.Web.AgentDoor`, both kinds). Every decision is
  `Workshop.Handlers.Docs`'s; this hands it who is asking, the path's
  slug, the query and the body.
  """
  use Phoenix.Controller, formats: [:json]

  import Workshop.Web.Reply

  alias Workshop.Handlers.Docs

  defp who(conn) do
    case conn.private[:workshop_agent] do
      nil -> Docs.person(Workshop.Config.host().reader(conn))
      agent -> Docs.agent(agent)
    end
  end

  def list(conn, params), do: reply(conn, Docs.list_json(who(conn), params))

  def show(conn, %{"slug" => slug} = p),
    do: reply(conn, Docs.get_json(who(conn), slug, p["v"], p["section"]))

  def question_search(conn, params), do: reply(conn, Docs.question_search_json(who(conn), params))

  def history(conn, %{"slug" => slug} = p),
    do: reply(conn, Docs.history_json(who(conn), slug, p["before"]))

  def orientation(conn, _params), do: reply(conn, Docs.orientation_json(who(conn)))
  def create(conn, _params), do: reply(conn, Docs.create_json(who(conn), conn.body_params))

  def save(conn, %{"slug" => slug}),
    do: reply(conn, Docs.save_json(who(conn), slug, conn.body_params))

  def edit(conn, %{"slug" => slug}),
    do: reply(conn, Docs.edit_json(who(conn), slug, conn.body_params))

  def questions(conn, %{"slug" => slug}),
    do: reply(conn, Docs.questions_json(who(conn), slug, conn.body_params))

  def links(conn, _params), do: reply(conn, Docs.links_json(who(conn)))

  def restore(conn, %{"slug" => slug}),
    do: reply(conn, Docs.restore_json(who(conn), slug, conn.body_params))

  def delete(conn, %{"slug" => slug}),
    do: reply(conn, Docs.delete_json(who(conn), slug, conn.body_params, true))

  def undelete(conn, %{"slug" => slug}),
    do: reply(conn, Docs.delete_json(who(conn), slug, conn.body_params, false))

  def tags(conn, _params), do: reply(conn, Docs.tags_json(who(conn)))

  def create_tag(conn, _params),
    do: reply(conn, Docs.create_tag_json(who(conn), conn.body_params))

  def update_tag(conn, %{"slug" => slug}),
    do: reply(conn, Docs.update_tag_json(who(conn), slug, conn.body_params))

  def delete_tag(conn, %{"slug" => slug}), do: reply(conn, Docs.delete_tag_json(who(conn), slug))

  def board(conn, params), do: reply(conn, Docs.board_json(who(conn), params))
  def views(conn, _params), do: reply(conn, Docs.views_json(who(conn)))

  def create_view(conn, _params),
    do: reply(conn, Docs.create_view_json(who(conn), conn.body_params))

  def update_view(conn, %{"slug" => slug}),
    do: reply(conn, Docs.update_view_json(who(conn), slug, conn.body_params))

  def delete_view(conn, %{"slug" => slug}),
    do: reply(conn, Docs.delete_view_json(who(conn), slug))
end
