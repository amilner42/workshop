defmodule Workshop.Web.TruthsController do
  @moduledoc """
  The knowledge base's doors (docs/workshop.md, "Truths"): the agent's
  under `<path>/agent` (behind `Workshop.Web.AgentDoor`, each route naming
  its kinds) and people's under `path` (behind `Workshop.Web.Door`). Every
  decision is `Workshop.Handlers.Truths`'s; this hands it the agent or
  the reader, the path's id, the query and the body, and writes the
  answer.
  """
  use Phoenix.Controller, formats: [:json]

  import Workshop.Web.Reply

  alias Workshop.Handlers.Truths

  defp agent(conn), do: Map.fetch!(conn.private, :workshop_agent)
  defp reader(conn), do: Workshop.Config.host().reader(conn)

  # ---- the agent ----

  def brief(conn, _params), do: reply(conn, Truths.brief_json(agent(conn), now()))
  def search(conn, params), do: reply(conn, Truths.search_json(agent(conn), params))
  def list(conn, params), do: reply(conn, Truths.list_json(agent(conn), params))
  def get(conn, %{"id" => id}), do: reply(conn, Truths.get_json(agent(conn), id))

  def create(conn, _params),
    do: reply(conn, Truths.create_json(agent(conn), conn.body_params, now()))

  def link(conn, %{"id" => id}),
    do: reply(conn, Truths.link_json(agent(conn), id, conn.body_params))

  def unlink(conn, %{"id" => id}),
    do: reply(conn, Truths.unlink_json(agent(conn), id, conn.body_params))

  def tags(conn, %{"id" => id}),
    do: reply(conn, Truths.tags_json(agent(conn), id, conn.body_params))

  def retire(conn, %{"id" => id}),
    do: reply(conn, Truths.retire_json(agent(conn), id, conn.body_params))

  def dispute(conn, %{"id" => id}),
    do: reply(conn, Truths.dispute_json(agent(conn), id, conn.body_params, now()))

  def dismiss(conn, %{"id" => id}), do: reply(conn, Truths.dismiss_json(agent(conn), id))

  # ---- people ----

  def people_list(conn, params), do: reply(conn, Truths.people_list_json(reader(conn), params))
  def people_pinned(conn, _params), do: reply(conn, Truths.people_pinned_json(reader(conn)))

  def people_get(conn, %{"id" => id} = params),
    do: reply(conn, Truths.people_get_json(reader(conn), id, params["part"]))

  def confirm(conn, %{"id" => id}), do: reply(conn, Truths.confirm_json(reader(conn), id))

  def people_dispute(conn, %{"id" => id}),
    do: reply(conn, Truths.people_dispute_json(reader(conn), id, conn.body_params, now()))

  def keep(conn, %{"id" => id}), do: reply(conn, Truths.keep_json(reader(conn), id))

  def people_dismiss(conn, %{"id" => id}),
    do: reply(conn, Truths.people_dismiss_json(reader(conn), id))

  def pin(conn, %{"id" => id}), do: reply(conn, Truths.pin_json(reader(conn), id, true))
  def unpin(conn, %{"id" => id}), do: reply(conn, Truths.pin_json(reader(conn), id, false))

  def people_retire(conn, %{"id" => id}),
    do: reply(conn, Truths.people_retire_json(reader(conn), id, conn.body_params))
end
