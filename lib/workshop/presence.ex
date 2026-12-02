defmodule Workshop.Presence do
  @moduledoc """
  Whether an agent's loop is checking in (docs/workshop.md, "My agent").
  Each inbox poll calls `seen/1` with the agent's key (`deployer` or
  `builder:<id>`); the moment is written to `workshop_presence` at most
  every `write_every_s/0` seconds per key on this node (an ETS table
  remembers the last write), so a long poll every ~25 s costs one small
  write at most. An agent seen within `Workshop.Config.online_window_s/0`
  (sixty seconds by default; host config only, never a request) is
  online.

  Like the limiter, this is a brake on writes, not a record: a node that
  restarts writes again at the next poll. A presence write that fails is
  dropped (it never fails a poll).
  """

  use GenServer
  require Logger

  @table __MODULE__
  @write_every_s 20

  @doc "The fewest seconds between two writes of one agent's moment on a node."
  def write_every_s, do: @write_every_s

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    :ets.new(@table, [:set, :public, :named_table, write_concurrency: true])
    {:ok, %{}}
  end

  @doc "The key an agent's moment is kept under."
  def key(%{kind: "builder", id: id}), do: "builder:" <> Integer.to_string(id)
  def key(_deployer), do: "deployer"

  @doc """
  The agent checked in now: written through `write` (the store's
  `put_seen/1`) unless this node wrote its moment less than
  `write_every_s/0` ago.
  """
  def seen(agent, write, now_s \\ System.system_time(:second)) do
    k = key(agent)

    due? =
      try do
        case :ets.lookup(@table, k) do
          [{^k, last}] when now_s - last < @write_every_s -> false
          _ -> :ets.insert(@table, {k, now_s})
        end
      rescue
        ArgumentError -> true
      end

    if due? do
      try do
        write.(k)
      rescue
        e -> Logger.warning("workshop presence not written: #{Exception.message(e)}")
      end
    end

    :ok
  end

  @doc "Forget every moment this node wrote. Tests only."
  def reset do
    :ets.delete_all_objects(@table)
    :ok
  rescue
    ArgumentError -> :ok
  end

  @doc "Online at `now_ms`: seen within the window."
  def online?(nil, _now_ms), do: false

  def online?(seen_ms, now_ms) when is_integer(seen_ms),
    do: now_ms - seen_ms < Workshop.Config.online_window_s() * 1000
end
