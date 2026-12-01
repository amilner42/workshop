defmodule Workshop.TestForgery do
  @moduledoc false
  # The host's forgery protection, as a JSON API's: 403 `csrf`.
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: Plug.CSRFProtection.init(opts)

  @impl true
  def call(conn, opts) do
    Plug.CSRFProtection.call(conn, opts)
  rescue
    Plug.CSRFProtection.InvalidCSRFTokenError ->
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(403, ~s({"ok":false,"error":{"code":"csrf","message":"Reload the page."}}))
      |> halt()
  end
end

defmodule Workshop.TestPageController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html, :json]
  import Plug.Conn

  # The host's sign-in: the session names the account (and `viewing`
  # makes it a read-only view of it), and the page's CSRF token.
  def sign_in(conn, %{"id" => id} = params) do
    token = Plug.CSRFProtection.get_csrf_token()

    conn
    |> put_session("user_id", id)
    |> put_session("viewing", params["viewing"] == "1")
    |> json(%{csrf: token})
  end

  # The host's page route: the shell for a role-holder, the unknown page
  # for everyone else.
  def workshop(conn, _params) do
    if Workshop.enter?(Workshop.TestHost.reader(conn)) do
      send_resp(conn, 200, "<html>shell</html>")
    else
      raise Phoenix.Router.NoRouteError, conn: conn, router: Workshop.TestRouter
    end
  end
end

defmodule Workshop.TestRouter do
  @moduledoc false
  use Phoenix.Router
  import Plug.Conn
  import Workshop.Router

  pipeline :browser do
    plug :fetch_session
    plug Plug.CSRFProtection
  end

  workshop_routes(before: [:fetch_session], forgery: [Workshop.TestForgery])

  scope "/" do
    pipe_through :browser
    get "/sign_in/:id", Workshop.TestPageController, :sign_in
    get "/workshop", Workshop.TestPageController, :workshop
    get "/workshop/t/:id", Workshop.TestPageController, :workshop
    get "/workshop/releases", Workshop.TestPageController, :workshop
  end
end

defmodule Workshop.TestSocket do
  @moduledoc false
  use Phoenix.Socket

  channel "workshop:*", Workshop.Channel

  @impl true
  def connect(_params, socket, connect_info) do
    session = connect_info[:session] || %{}

    {:ok,
     socket
     |> assign(:user_id, session["user_id"])
     |> assign(:viewing, session["viewing"] == true)}
  end

  @impl true
  def id(_socket), do: nil
end

defmodule Workshop.TestErrorJSON do
  @moduledoc false
  # The host's answer to an unknown address (and any error).
  def render(template, _assigns),
    do: %{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}
end

defmodule Workshop.TestEndpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :workshop

  @session [store: :cookie, key: "_workshop_test", signing_salt: "test-salt"]

  socket "/socket", Workshop.TestSocket, websocket: [connect_info: [session: @session]]

  plug Workshop.Web.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Jason

  plug Plug.Session, @session
  plug Workshop.TestRouter
end
