defmodule Workshop.Web.SkillsController do
  @moduledoc """
  The library's skills for people, read only (docs/workshop.md, "Skills"):
  every decision is `Workshop.Handlers.Skills`'s.
  """
  use Phoenix.Controller, formats: [:json]

  import Workshop.Web.Reply

  alias Workshop.Handlers.Skills

  defp reader(conn), do: Workshop.Config.host().reader(conn)

  def list(conn, _params), do: reply(conn, Skills.list_json(reader(conn)))
  def show(conn, %{"name" => name}), do: reply(conn, Skills.get_json(reader(conn), name))
end
