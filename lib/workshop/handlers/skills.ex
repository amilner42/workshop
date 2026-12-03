defmodule Workshop.Handlers.Skills do
  @moduledoc """
  The library's skills, read only, for people (docs/workshop.md, "Skills"):
  `GET skills` (the list) and `GET skills/:name` (one, in full). A
  role-holder's only (anybody else: the unknown answer); each read spends
  one of the account's minute of acts. Agents have no door here: what
  they load is the host's copy (`mix workshop.skills`).
  """

  import Workshop.Json, only: [object: 1, ok: 1]

  alias Workshop.Handlers.People
  alias Workshop.Rules
  alias Workshop.Skills.Shown

  @doc "`GET skills`: `{version, skills: [{name, description}]}`, by name."
  def list_json(reader) do
    with {:ok, {user_id, _role}} <- Rules.enter(reader),
         :ok <- People.acting(user_id) do
      {:ok,
       ok([
         {"version", Workshop.version()},
         {"skills",
          Enum.map(Shown.all(), &object([{"name", &1.name}, {"description", &1.description}]))}
       ])}
    end
  end

  @doc """
  `GET skills/:name`: `{version, skill: {name, description, body,
  references: [{file, text}], sources: [{file, text}]}}`; an unknown name 404.
  """
  def get_json(reader, name) do
    with {:ok, {user_id, _role}} <- Rules.enter(reader),
         :ok <- People.acting(user_id),
         %{} = s <- Shown.get(name) || {:error, Rules.not_found()} do
      files = fn list -> Enum.map(list, &object([{"file", &1.file}, {"text", &1.text}])) end

      {:ok,
       ok([
         {"version", Workshop.version()},
         {"skill",
          object([
            {"name", s.name},
            {"description", s.description},
            {"body", s.body},
            {"references", files.(s.references)},
            {"sources", files.(s.sources)}
          ])}
       ])}
    end
  end
end
