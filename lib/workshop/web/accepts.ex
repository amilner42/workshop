defmodule Workshop.Web.Accepts do
  @moduledoc false
  # `Phoenix.Controller.accepts(conn, ["json"])` as a module plug, so the
  # routes do not depend on what the host's router imports.
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts), do: Phoenix.Controller.accepts(conn, ["json"])
end
