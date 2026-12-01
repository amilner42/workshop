defmodule Workshop.Web.Door do
  @moduledoc """
  The Workshop's people doors ask who is there before anything else
  answers (docs/workshop.md, "Who can see it"): a guest, an account with no
  role and any session the host names no reader for are answered here --
  before forgery protection, whose 403 would say a route exists, and
  before the body is read -- exactly as an unknown address is
  (`unknown!/1`). The rule is `Workshop.Rules.enter/1`; every handler asks
  it again.
  """

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    case Workshop.Rules.enter(Workshop.Config.host().reader(conn)) do
      {:ok, _} -> conn
      {:error, _} -> unknown!(conn)
    end
  end

  @doc """
  The answer an address with no route gets. By default the router's own:
  `Phoenix.Router.NoRouteError` (a 404 the host's error view renders, as
  for any unknown address). A host whose unknown addresses answer
  otherwise names its own with `config :workshop, not_found: {Mod, :fun}`;
  `Mod.fun(conn)` answers (halted) or raises.
  """
  def unknown!(conn) do
    case Workshop.Config.not_found() do
      {mod, fun} ->
        conn |> then(&apply(mod, fun, [&1])) |> Plug.Conn.halt()

      nil ->
        raise Phoenix.Router.NoRouteError, conn: conn, router: conn.private[:phoenix_router]
    end
  end
end
