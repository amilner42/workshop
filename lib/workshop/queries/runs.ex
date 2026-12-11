defmodule Workshop.Queries.Runs do
  @moduledoc """
  The node's runs of saved queries (docs/workshop.md, "Queries"): a cache,
  single flight, a cap on runs at once, and a hard stop.

    * **Cached** per query version: a result for 60 s, an error for 10 s.
      A fresh run (Run again) skips the cache and replaces what it held.
    * **Single flight**: a run asked for while the same version is already
      running waits for that run's answer; it never starts a second one.
    * **At most `Workshop.Queries.concurrency/0` runs at once** on this
      node (default 2), so charts can never take the host's pool: past it
      the answer is `:busy` at once, never a wait.
    * **A budget a caller**, counted only for runs that really run (an
      answer from the cache or from another caller's run costs nothing):
      `Workshop.Queries.runs_per_minute/0` runs and
      `Workshop.Queries.run_ms_per_minute/0` of running time a minute.
    * **A hard stop**: each run is a task under `Workshop.Queries.Tasks`;
      if it has not answered 2 s after its statement timeout, it is killed
      (its connection is dropped by the pool and Postgres ends the
      backend's work) and every waiter is told it ran too long.
  """
  use GenServer

  alias Workshop.Queries
  alias Workshop.Queries.Runner

  @cache_max 64

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  The rows of `key` (a query version, `{base_id, version}`) running `sql`:
  `{:ok, result, at_ms}`, `{:error, sentence, at_ms}` or `:busy`.
  `runner` is for the tests (a function of the SQL).
  """
  def run(key, sql, fresh?, caller \\ "test", runner \\ &Runner.run/1) do
    GenServer.call(__MODULE__, {:run, key, sql, fresh?, caller, runner}, kill_after() + 5_000)
  end

  @doc "Forget every cached answer (the tests)."
  def clear, do: GenServer.call(__MODULE__, :clear)

  @doc "How many runs are in flight now."
  def running, do: GenServer.call(__MODULE__, :running)

  defp kill_after, do: Queries.timeout_ms() + 2_000

  @impl true
  def init(_), do: {:ok, %{cache: %{}, flights: %{}, spent: %{}}}

  @impl true
  def handle_call(:clear, _from, state), do: {:reply, :ok, %{state | cache: %{}, spent: %{}}}
  def handle_call(:running, _from, state), do: {:reply, map_size(state.flights), state}

  def handle_call({:run, key, sql, fresh?, caller, runner}, from, state) do
    now = now()
    {runs, ms} = spent(state, caller, now)

    cond do
      Map.has_key?(state.flights, key) ->
        {:noreply, update_in(state.flights[key].waiters, &[from | &1])}

      not fresh? and fresh_cached?(state, key, now) ->
        {:reply, state.cache[key].answer, state}

      map_size(state.flights) >= Queries.concurrency() ->
        {:reply, :busy, state}

      runs >= Queries.runs_per_minute() or ms >= Queries.run_ms_per_minute() ->
        {:reply, :limited, state}

      true ->
        task = Task.Supervisor.async_nolink(Workshop.Queries.Tasks, fn -> runner.(sql) end)
        timer = Process.send_after(self(), {:too_long, key, task.ref}, kill_after())
        flight = %{task: task, timer: timer, waiters: [from], caller: caller, started: now}
        state = %{state | spent: Map.put(state.spent, caller, {minute(now), runs + 1, ms})}
        {:noreply, put_in(state.flights[key], flight)}
    end
  end

  @impl true
  def handle_info({ref, outcome}, state) when is_reference(ref) do
    case flight_of(state, ref) do
      {key, flight} ->
        Process.demonitor(ref, [:flush])
        Process.cancel_timer(flight.timer)
        {:noreply, land(state, key, flight, outcome)}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _, _reason}, state) do
    case flight_of(state, ref) do
      {key, flight} ->
        Process.cancel_timer(flight.timer)
        {:noreply, land(state, key, flight, {:error, "The query could not be run."})}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:too_long, key, ref}, state) do
    case state.flights[key] do
      %{task: %{ref: ^ref, pid: pid}} = flight ->
        Process.demonitor(ref, [:flush])
        Process.exit(pid, :kill)

        {:noreply,
         land(
           state,
           key,
           flight,
           {:error, "The query ran past #{Queries.timeout_ms()} ms and was stopped."}
         )}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp land(state, key, flight, outcome) do
    at = now()
    state = charge(state, flight, at)

    {answer, ttl} =
      case outcome do
        {:ok, result} -> {{:ok, result, at}, Queries.ok_ttl_ms()}
        {:error, sentence} -> {{:error, sentence, at}, Queries.error_ttl_ms()}
        # Off: never kept (the check itself is kept, per repo).
        {:off, sentence} -> {{:off, sentence}, 0}
      end

    Enum.each(flight.waiters, &GenServer.reply(&1, answer))

    cache =
      state.cache
      |> Map.reject(fn {_, entry} -> entry.until < at end)
      |> Map.put(key, %{answer: answer, until: at + ttl})
      |> trim()

    %{state | cache: cache, flights: Map.delete(state.flights, key)}
  end

  # The minute's runs and running time of a caller.
  defp spent(state, caller, now) do
    case state.spent[caller] do
      {m, runs, ms} -> if m == minute(now), do: {runs, ms}, else: {0, 0}
      nil -> {0, 0}
    end
  end

  defp charge(state, %{caller: caller, started: started}, at) do
    {runs, ms} = spent(state, caller, at)

    %{
      state
      | spent: Map.put(state.spent, caller, {minute(at), max(runs, 1), ms + (at - started)})
    }
  end

  defp minute(ms), do: div(ms, 60_000)

  defp trim(cache) when map_size(cache) <= @cache_max, do: cache

  defp trim(cache) do
    cache
    |> Enum.sort_by(fn {_, e} -> e.until end, :desc)
    |> Enum.take(@cache_max)
    |> Map.new()
  end

  defp fresh_cached?(state, key, now) do
    case state.cache[key] do
      %{until: until} -> until >= now
      nil -> false
    end
  end

  defp flight_of(state, ref) do
    Enum.find(state.flights, fn {_, f} -> f.task.ref == ref end)
  end

  defp now, do: System.system_time(:millisecond)
end
