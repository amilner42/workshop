defmodule Workshop.Web.DoorTest do
  @moduledoc """
  The Workshop's doors say nothing to anybody without a role: whatever the
  method, the `Accept` header or the body, the answer is the one an
  unknown address gets -- status and body alike -- and a large anonymous
  upload is not read first.
  """
  use Workshop.ConnCase, async: false

  defp answer(fun) do
    case unknown_answer(fun) do
      {:unknown, _} = u -> u
      %Plug.Conn{} = c -> {c.status, c.resp_body, get_resp_header(c, "content-type")}
    end
  end

  for {method, path} <- [
        {:get, "/papi/workshop"},
        {:post, "/papi/workshop/threads"},
        {:get, "/papi/workshop/bell"},
        {:post, "/papi/workshop/bell/read"},
        {:post, "/papi/workshop/messages/1/react"},
        {:post, "/papi/workshop/threads/1/pin"},
        {:post, "/papi/workshop/threads/1/unpin"},
        {:get, "/papi/workshop/agent/inbox"},
        {:post, "/papi/workshop/agent/messages"},
        {:post, "/papi/workshop/agent/threads/1/title"},
        {:get, "/papi/workshop/agents"},
        {:post, "/papi/workshop/agents/mine"},
        {:post, "/papi/workshop/agents/mine/revoke"},
        {:post, "/papi/workshop/agents/requests"},
        {:post, "/papi/workshop/agents/requests/1/approve"},
        {:post, "/papi/workshop/agents/requests/1/decline"},
        {:post, "/papi/workshop/agents/reveal"},
        {:post, "/papi/workshop/agents/route"},
        {:post, "/papi/workshop/agents/1/revoke"},
        {:post, "/papi/workshop/threads/1/agent"},
        {:get, "/papi/workshop/telegram"},
        {:post, "/papi/workshop/telegram/token"},
        {:post, "/papi/workshop/telegram/code"},
        {:post, "/papi/workshop/telegram/check"},
        {:post, "/papi/workshop/telegram/settings"},
        {:post, "/papi/workshop/telegram/remove"},
        {:get, "/papi/workshop/skills"},
        {:get, "/papi/workshop/skills/workshop-the-loop"}
      ] do
    test "#{method} #{path} for a stranger answers as an unknown address" do
      unknown = fn conn ->
        dispatch(conn, @endpoint, unquote(method), "/papi/no/such/address", %{})
      end

      door = fn conn -> dispatch(conn, @endpoint, unquote(method), unquote(path), %{}) end
      html = fn -> build_conn() |> put_req_header("accept", "text/html") end

      assert answer(fn -> door.(build_conn()) end) == answer(fn -> unknown.(build_conn()) end)
      assert answer(fn -> door.(html.()) end) == answer(fn -> unknown.(html.()) end)
      assert answer(fn -> door.(build_conn()) end) == {:unknown, 404}

      # The rendered answer, as the host renders any unknown address.
      a = dispatch(build_conn(), @endpoint, unquote(method), unquote(path), %{})
      b = dispatch(build_conn(), @endpoint, unquote(method), "/papi/no/such/address", %{})
      assert {a.status, a.resp_body} == {b.status, b.resp_body}
    end
  end

  test "an anonymous 10 MB multipart is answered without reading it" do
    boundary = "wsboundary"
    big = :binary.copy("a", 10_000_000)

    body =
      "--#{boundary}\r\ncontent-disposition: form-data; name=\"images[]\"; filename=\"x.png\"\r\n" <>
        "content-type: image/png\r\n\r\n#{big}\r\n--#{boundary}--\r\n"

    conn =
      Plug.Test.conn(:post, "/papi/workshop/threads", body)
      |> put_req_header("content-type", "multipart/form-data; boundary=#{boundary}")
      |> Workshop.TestEndpoint.call([])

    assert conn.status == 404
    assert %Plug.Conn.Unfetched{} = conn.body_params
  end

  test "a host may name its own unknown answer" do
    Application.put_env(:workshop, :not_found, {__MODULE__, :teapot})

    try do
      conn = get(build_conn(), "/papi/workshop")
      assert conn.status == 418
      assert conn.resp_body == "nothing"
    after
      Application.delete_env(:workshop, :not_found)
    end
  end

  def teapot(conn), do: Plug.Conn.send_resp(conn, 418, "nothing")

  test "the endpoint's parser leaves only the Workshop's bodies unread" do
    conn =
      Plug.Test.conn(:post, "/papi/workshop/threads", ~s({"a":1}))
      |> put_req_header("content-type", "application/json")

    opts = Workshop.Web.Parsers.init(parsers: [:json], json_decoder: Jason)
    assert %Plug.Conn.Unfetched{} = Workshop.Web.Parsers.call(conn, opts).body_params

    other =
      Plug.Test.conn(:post, "/papi/other", ~s({"a":1}))
      |> put_req_header("content-type", "application/json")

    assert %{"a" => 1} = Workshop.Web.Parsers.call(other, opts).body_params

    near =
      Plug.Test.conn(:post, "/papi/workshopx", ~s({"a":1}))
      |> put_req_header("content-type", "application/json")

    assert %{"a" => 1} = Workshop.Web.Parsers.call(near, opts).body_params
  end
end
