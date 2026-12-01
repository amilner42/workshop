defmodule Workshop.DataCase do
  @moduledoc false
  # Rows, through the sandbox: shared with every process the test starts
  # when it is not async.
  use ExUnit.CaseTemplate

  using do
    quote do
      import Workshop.Fixtures
      alias Workshop.TestRepo, as: Repo
    end
  end

  setup tags do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Workshop.TestRepo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(owner) end)
    Workshop.Limiter.reset()
    :ok
  end
end

defmodule Workshop.ConnCase do
  @moduledoc false
  # The doors through the test endpoint. `post`/`put` send a map as JSON
  # (the Workshop's JSON doors read JSON alone), except a map holding an
  # upload, which goes as multipart as a browser would send it.
  use ExUnit.CaseTemplate

  using do
    quote do
      import Plug.Conn
      import Phoenix.ConnTest, except: [post: 2, post: 3, put: 2, put: 3]
      import Workshop.Fixtures
      import Workshop.ConnCase, only: [post: 2, post: 3, put: 2, put: 3]
      alias Workshop.TestRepo, as: Repo
      @endpoint Workshop.TestEndpoint
    end
  end

  setup tags do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(Workshop.TestRepo, shared: not tags[:async])
    previous = System.get_env("WORKSHOP_AGENT_TOKEN")
    System.put_env("WORKSHOP_AGENT_TOKEN", Workshop.Fixtures.token())
    Workshop.Limiter.reset()

    on_exit(fn ->
      if previous,
        do: System.put_env("WORKSHOP_AGENT_TOKEN", previous),
        else: System.delete_env("WORKSHOP_AGENT_TOKEN")

      Ecto.Adapters.SQL.Sandbox.stop_owner(owner)
    end)

    :ok
  end

  def post(conn, path, params \\ nil), do: dispatch(conn, :post, path, params)
  def put(conn, path, params \\ nil), do: dispatch(conn, :put, path, params)

  defp dispatch(conn, method, path, params) do
    conn =
      if is_map(params) and not files?(params) and
           Plug.Conn.get_req_header(conn, "content-type") == [] do
        Plug.Conn.put_req_header(conn, "content-type", "application/json")
      else
        conn
      end

    Phoenix.ConnTest.dispatch(conn, Workshop.TestEndpoint, method, path, params)
  end

  defp files?(%Plug.Upload{}), do: true
  defp files?(%{} = map), do: Enum.any?(Map.values(map), &files?/1)
  defp files?(list) when is_list(list), do: Enum.any?(list, &files?/1)
  defp files?(_), do: false
end

defmodule Workshop.Fixtures do
  @moduledoc false
  alias Workshop.TestRepo

  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
       )

  def png, do: @png
  def token, do: String.duplicate("t0k3n-", 8)

  @doc "An account in the host's table, with a Workshop role (or none)."
  def account(role \\ nil, prefix \\ "ws") do
    n = System.unique_integer([:positive])
    id = Ecto.UUID.generate()
    name = "#{prefix}#{n}"
    TestRepo.query!("INSERT INTO users (id, name) VALUES ($1::text::uuid, $2)", [id, name])
    if role, do: {:ok, _} = Workshop.Roles.grant(name, role, true)
    %{id: id, name: name}
  end

  @doc "A browser signed into the account (its session cookie), ready to recycle."
  def signed_in(%{id: id}, opts \\ []) do
    viewing = if opts[:viewing], do: "?viewing=1", else: ""

    Phoenix.ConnTest.build_conn()
    |> Phoenix.ConnTest.dispatch(Workshop.TestEndpoint, :get, "/sign_in/#{id}#{viewing}", nil)
    |> Phoenix.ConnTest.recycle()
  end

  @doc "A browser signed in, and the page's CSRF token, with forgery protection on."
  def page(user, opts \\ []) do
    conn =
      Phoenix.ConnTest.build_conn()
      |> Phoenix.ConnTest.dispatch(
        Workshop.TestEndpoint,
        :get,
        "/sign_in/#{user.id}#{if opts[:viewing], do: "?viewing=1", else: ""}",
        nil
      )

    %{"csrf" => token} = Jason.decode!(conn.resp_body)

    {conn
     |> Phoenix.ConnTest.recycle()
     |> Plug.Conn.put_private(:plug_skip_csrf_protection, false), token}
  end

  def guest, do: Phoenix.ConnTest.build_conn()

  def agent(conn \\ Phoenix.ConnTest.build_conn(), token \\ token()) do
    Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token)
  end

  def png_upload(bytes \\ @png) do
    path = Path.join(System.tmp_dir!(), "ws-#{System.unique_integer([:positive])}.png")
    File.write!(path, bytes)
    %Plug.Upload{path: path, filename: "still.png", content_type: "image/png"}
  end

  def card(thread_id, ref, title \\ "Ship") do
    Workshop.Store.post(%{
      thread_id: thread_id,
      user_id: nil,
      kind: "approval",
      body: "x",
      replies: [],
      card: {title, ref},
      answer_of: nil,
      uploads: []
    })
  end

  def text(thread_id, user_id, body \\ "words") do
    Workshop.Store.post(%{
      thread_id: thread_id,
      user_id: user_id,
      kind: "text",
      body: body,
      replies: [],
      card: nil,
      answer_of: nil,
      uploads: []
    })
  end

  @doc """
  What a request answered, when it is the answer an unknown address gets
  (the router's `NoRouteError`, however the endpoint delivers it):
  `{:unknown, 404}`; any other answer as it is.
  """
  def unknown_answer(fun) do
    case fun.() do
      %Plug.Conn{status: 404, assigns: %{reason: %Phoenix.Router.NoRouteError{}}} ->
        {:unknown, 404}

      other ->
        other
    end
  rescue
    e in Plug.Conn.WrapperError -> unknown_reason(e.reason)
    e -> unknown_reason(e)
  end

  defp unknown_reason(%Phoenix.Router.NoRouteError{}), do: {:unknown, 404}
  defp unknown_reason(e), do: reraise(e, [])

  @doc "The slot server has heard every holder go, asked again for up to two seconds."
  def none_held(tries \\ 200) do
    case Workshop.UploadSlots.held() do
      {0, _} ->
        true

      _ when tries > 0 ->
        Process.sleep(10)
        none_held(tries - 1)

      _ ->
        false
    end
  end
end
