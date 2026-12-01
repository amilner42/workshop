defmodule Workshop.TestHost do
  @moduledoc false
  # A host as small as the behaviour allows: the reader is the session's
  # "user_id", unless the session is a read-only view ("viewing"), which
  # names nobody.
  @behaviour Workshop.Host

  @impl true
  def reader(conn) do
    if Plug.Conn.get_session(conn, "viewing"),
      do: nil,
      else: Plug.Conn.get_session(conn, "user_id")
  end

  @impl true
  def socket_reader(socket) do
    if socket.assigns[:viewing] do
      nil
    else
      id = socket.assigns[:user_id]
      # The browser's account asked again now: a signed-out one is nobody.
      if id && signed_in?(id), do: id
    end
  end

  def signed_in?(id), do: not :ets.member(signed_out(), id)
  def sign_out(id), do: :ets.insert(signed_out(), {id})

  defp signed_out do
    case :ets.whereis(:workshop_test_signed_out) do
      :undefined -> :ets.new(:workshop_test_signed_out, [:set, :public, :named_table])
      _ -> :workshop_test_signed_out
    end
  end
end
