defmodule Workshop.Host do
  @moduledoc """
  What differs per host app (docs/host.md): who is reading. Everything
  else the Workshop reads itself, from the host's `users` table (`id`
  uuid, `name` the username, `workshop_role`).

      config :workshop, host: MyApp.WorkshopHost

  **Who is reading is the whole door.** `reader/1` and `socket_reader/1`
  answer the account id (a uuid string) the request acts for, or nil.
  Answer nil for a guest and for every session that must not see the
  Workshop even though it names an account: a read-only "view as" of
  another account, a support session, anything that is not that account
  itself. The Workshop then answers that session exactly as it answers
  an unknown address, at every door.
  """

  @typedoc "An account id: `users.id`, a uuid as a string."
  @type user_id :: String.t()

  @doc """
  The account the request acts for, or nil. Called by the door plug before
  forgery protection and before the body is read, so it may only use what
  the host's `before` plugs (`Workshop.Router.workshop_routes/1`) have put
  on the conn: a fetched session, assigns.
  """
  @callback reader(Plug.Conn.t()) :: user_id() | nil

  @doc """
  The account a socket acts for, or nil, asked when a `workshop:*` topic is
  joined and again every minute, before every push and when the account's
  role changes. Read the current truth here (a sign-out on that browser
  since the socket connected must answer nil or another account), not
  only what the socket was given at connect.
  """
  @callback socket_reader(Phoenix.Socket.t()) :: user_id() | nil
end
