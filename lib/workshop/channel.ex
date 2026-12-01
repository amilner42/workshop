defmodule Workshop.Channel do
  @moduledoc """
  The Workshop live (docs/workshop.md, "Live"): `workshop:<thread id>`
  pushes a thread's new messages (`message`), its cards' answers and
  withdrawals (`card`), the agent's status (`status`) and a rename
  (`thread`); `workshop:lobby` pushes `activity`, one line per message
  anywhere (and per archive, unarchive, status, withdrawal and release),
  for the list's unread counts and order, and to the reader's own lobby
  channels alone `read` (`{thread_ids}`: their read marks moved, in any
  tab; `workshop_reader:<user id>` on the PubSub), for the bell. Everything is broadcast through
  the PubSub, so every machine's subscribers hear it; the channel keeps no
  state of its own.

  The host adds one line to its socket:

      channel "workshop:*", Workshop.Channel

  Joining asks the Workshop's one rule (`Workshop.Handlers.People.join/2`,
  with the reader `c:Workshop.Host.socket_reader/1` names): a role-holder
  only, and only a thread that exists. Anybody else is answered what a
  topic with no channel is answered (`unmatched topic`), so the socket
  does not say the Workshop exists.

  The rule is asked again, and the channel leaves when it no longer holds:
  every minute, before every push, and at once when the account's role
  changes (`workshop_role:<user id>`, `Workshop.Roles.tell_role_changed/2`).
  Each time the socket's reader is asked again, so a sign-out or another
  sign-in on that browser ends the joins too.

  A thread's channel also pushes `reactions` (`{message_id, reactions}`:
  someone's reaction on or off) and relays `typing`. The one thing sent up
  a channel is `typing` on a thread's topic (the payload is ignored): the
  rule is asked again first, a socket relays at most one each 0.4 s and an
  account `typing_per_minute/0` a minute (the rest are dropped), and it goes
  to the thread's other subscribers as `{user_id, name, typing: true}`,
  the name read from the account, never from the request. It is never
  stored, never pushed back to the sender's own sockets, and never reaches
  the agent. A socket that leaves after typing says `typing: false`.
  People write everything else through the HTTP doors.
  """
  use Phoenix.Channel

  alias Workshop.Handlers.People

  @recheck_ms 60_000
  @typing_gap_ms 400
  @typing_quiet_ms 6_000

  @doc "Typing relays one account may send a minute, over all its sockets."
  def typing_per_minute, do: 40

  intercept ["message", "card", "status", "thread", "activity", "reactions", "typing"]

  @impl true
  def join("workshop:" <> topic, _params, socket) do
    reader = Workshop.Config.host().socket_reader(socket)

    case People.join(reader, topic) do
      {:ok, _role} ->
        Phoenix.PubSub.subscribe(Workshop.Config.pubsub(), "workshop_role:" <> reader)

        # The lobby also carries what is this reader's alone (`read`: their
        # marks moved, in any tab), for the bell.
        if topic == "lobby",
          do: Phoenix.PubSub.subscribe(Workshop.Config.pubsub(), "workshop_reader:" <> reader)

        Process.send_after(self(), :recheck, @recheck_ms)

        {:ok,
         socket
         |> assign(:workshop_topic, topic)
         |> assign(:workshop_reader, reader)}

      {:error, _} ->
        {:error, %{reason: "unmatched topic"}}
    end
  end

  @impl true
  def handle_in("typing", _payload, socket) do
    topic = socket.assigns[:workshop_topic]
    now = System.monotonic_time(:millisecond)
    last = socket.assigns[:workshop_typing_at]

    cond do
      topic in [nil, "lobby"] ->
        {:noreply, socket}

      last != nil and now - last < @typing_gap_ms ->
        {:noreply, socket}

      not still_in?(socket) ->
        {:stop, :normal, socket}

      true ->
        reader = socket.assigns.workshop_reader
        bucket = {"workshop_typing:" <> reader <> ":minute", typing_per_minute(), 60}

        case Workshop.Limiter.allow([bucket]) do
          :ok ->
            socket = named(socket)
            broadcast_from(socket, "typing", typing(socket, true))
            {:noreply, assign(socket, :workshop_typing_at, now)}

          _ ->
            {:noreply, socket}
        end
    end
  end

  def handle_in(_event, _payload, socket), do: {:noreply, socket}

  @impl true
  def handle_out("typing", payload, socket) do
    cond do
      not still_in?(socket) -> {:stop, :normal, socket}
      # The sender's other tabs: never their own dots.
      payload["user_id"] == socket.assigns[:workshop_reader] -> {:noreply, socket}
      true -> push_on(socket, "typing", payload)
    end
  end

  def handle_out(event, payload, socket) do
    if still_in?(socket) do
      push(socket, event, payload)
      {:noreply, socket}
    else
      {:stop, :normal, socket}
    end
  end

  @impl true
  def handle_info(:recheck, socket) do
    if still_in?(socket) do
      Process.send_after(self(), :recheck, @recheck_ms)
      {:noreply, socket}
    else
      {:stop, :normal, socket}
    end
  end

  def handle_info({:workshop_reader, event, payload}, socket) do
    if still_in?(socket) do
      push(socket, event, payload)
      {:noreply, socket}
    else
      {:stop, :normal, socket}
    end
  end

  def handle_info(:workshop_role_changed, socket) do
    if still_in?(socket), do: {:noreply, socket}, else: {:stop, :normal, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def terminate(_reason, socket) do
    at = socket.assigns[:workshop_typing_at]

    # Left (or the page closed) within moments of typing: the dots go at
    # once rather than when the receivers' own clocks run out.
    if at != nil and System.monotonic_time(:millisecond) - at < @typing_quiet_ms do
      Phoenix.Channel.Server.broadcast_from(
        Workshop.Config.pubsub(),
        self(),
        socket.topic,
        "typing",
        typing(socket, false)
      )
    end

    :ok
  end

  defp push_on(socket, event, payload) do
    push(socket, event, payload)
    {:noreply, socket}
  end

  # The sender's name, as the accounts table has it (read once a socket).
  defp named(socket) do
    if socket.assigns[:workshop_name],
      do: socket,
      else:
        assign(
          socket,
          :workshop_name,
          Workshop.Store.name(socket.assigns.workshop_reader) || "Someone"
        )
  end

  defp typing(socket, on?) do
    %{
      "user_id" => socket.assigns.workshop_reader,
      "name" => socket.assigns[:workshop_name] || "Someone",
      "typing" => on?
    }
  end

  @doc false
  def still_in?(socket) do
    reader = Workshop.Config.host().socket_reader(socket)

    reader != nil and reader == socket.assigns[:workshop_reader] and
      match?({:ok, _}, People.join(reader, socket.assigns.workshop_topic))
  end
end
