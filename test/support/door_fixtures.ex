defmodule Workshop.DoorFixtures do
  @moduledoc false
  # The doors as an agent and as people call them.
  import Phoenix.ConnTest, only: [build_conn: 0, json_response: 2]
  import Workshop.ConnCase, only: [post: 3]

  @endpoint Workshop.TestEndpoint
  @api "/papi/workshop"

  def as_agent(token \\ Workshop.Fixtures.token()),
    do: Workshop.Fixtures.agent(build_conn(), token)

  def agent_get(path, token \\ Workshop.Fixtures.token()),
    do: Phoenix.ConnTest.dispatch(as_agent(token), @endpoint, :get, @api <> "/agent" <> path, nil)

  def agent_post(path, body, token \\ Workshop.Fixtures.token()),
    do: post(as_agent(token), @api <> "/agent" <> path, body)

  def person_get(user, path),
    do:
      Phoenix.ConnTest.dispatch(
        Workshop.Fixtures.signed_in(user),
        @endpoint,
        :get,
        @api <> path,
        nil
      )

  def person_post(user, path, body \\ %{}),
    do: post(Workshop.Fixtures.signed_in(user), @api <> path, body)

  def ok!(conn), do: json_response(conn, 200)

  @doc "A thread the agent started (its words), as the deployer or a builder: its id."
  def thread(token \\ Workshop.Fixtures.token(), title \\ "Notes") do
    agent_post("/messages", %{"title" => title, "text" => "Starting."}, token)
    |> ok!()
    |> get_in(["thread", "id"])
  end

  @doc "The error code and status of a refused request."
  def refused(conn) do
    {conn.status, Jason.decode!(conn.resp_body)["error"]["code"]}
  end
end
