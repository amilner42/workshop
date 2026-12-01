defmodule Workshop.Web.Parsers do
  @moduledoc """
  The host endpoint's body parser, with the Workshop's bodies left unread
  (docs/host.md, "The endpoint"). Put it where the endpoint's
  `plug Plug.Parsers, ...` line was, with the same options:

      plug Workshop.Web.Parsers,
        parsers: [:urlencoded, :multipart, :json],
        pass: ["*/*"],
        json_decoder: Phoenix.json_library()

  A request under the Workshop's `path` passes unparsed: its body is read
  only after its door has let the caller in (`Workshop.Web.Body`), so
  nobody without a role makes the server read an upload, and an upload's
  size says nothing about whether the Workshop exists. Every other request
  is `Plug.Parsers` with the options given.
  """

  @behaviour Plug

  @impl true
  def init(opts), do: Plug.Parsers.init(opts)

  @impl true
  def call(conn, opts) do
    if workshop?(conn), do: conn, else: Plug.Parsers.call(conn, opts)
  end

  @doc "Whether the request is under the Workshop's path."
  def workshop?(%Plug.Conn{path_info: path_info}) do
    prefix = String.split(Workshop.Config.path(), "/", trim: true)
    Enum.take(path_info, length(prefix)) == prefix
  end
end
