defmodule Workshop.Web.NewlinesTest do
  @moduledoc """
  A message's line breaks are stored as `\\n` whatever the door sent: a
  multipart form (the page's message with images, `bin/workshop send
  --image`) carries CRLF. People's doors and the agent's alike.
  """
  use Workshop.ConnCase, async: false

  defp body(id) do
    [[body]] = Repo.query!("SELECT body FROM workshop_messages WHERE id = $1", [id]).rows
    body
  end

  test "CRLF from a multipart form is stored as LF, on the people's door and the agent's" do
    owner = account("owner")
    thread = Workshop.Store.create_thread("Lines", owner.id)

    said =
      owner
      |> signed_in()
      |> post("/papi/workshop/threads/#{thread.id}/messages", %{
        "text" => "One\r\ntwo\r\n",
        "images" => [png_upload()]
      })
      |> json_response(200)

    assert said["message"]["body"] == "One\ntwo"
    assert body(said["message"]["id"]) == "One\ntwo"

    agent =
      agent()
      |> post("/papi/workshop/agent/messages", %{
        "thread_id" => to_string(thread.id),
        "text" => "Built.\r\nStills next.",
        "images" => [png_upload()]
      })
      |> json_response(200)

    assert body(agent["message"]["id"]) == "Built.\nStills next."
  end
end
