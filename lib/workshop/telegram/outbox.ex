defmodule Workshop.Telegram.Outbox do
  @moduledoc """
  The owners' Telegram messages leave from here (docs/workshop.md,
  "Telegram"), per node, in the background: nothing a person or an agent
  does ever waits on Telegram.

    * `push/1` is a cast: it never blocks, and with the outbox not running
      it is dropped silently. A request or a broadcast that rang a bell
      has answered before anything here begins.
    * One job at a time, each in its own task (`Workshop.Telegram.Tasks`),
      so the queue keeps taking jobs while a call waits on the network; a
      task past twice its timeout is stopped.
    * Bounded: at most `queue` jobs wait (500 by default), counting those
      waiting to be tried again; past that the oldest queued one is dropped
      (or, when every place is a retry's, the newest), and counted
      (`stats/0`), with a warning at most once a minute naming only the
      count.
    * A send that fails for a reason that may pass (a 5xx, the network) is
      tried again up to `attempts` times in all, waiting `backoff_ms`, then
      twice that, and so on; a 429 waits what Telegram's `retry_after`
      says (at most `max_wait_ms`). Then it is dropped.
    * A 401 or 403 (the token revoked, the bot blocked) turns that owner's
      delivery off, and their panel says so.

  A job holds an account id and words, never a token: the token is
  unsealed inside the task that sends, as a `Workshop.Telegram.Secret`,
  and dropped with it.
  """

  use GenServer
  require Logger

  alias Workshop.{Bell, Config, Store, Telegram}
  alias Workshop.Telegram.Vault

  @tasks Workshop.Telegram.Tasks

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Hand a job over; never blocks."
  def push(job), do: GenServer.cast(__MODULE__, {:push, job})

  @doc "`%{queued, dropped, busy}` on this node."
  def stats, do: GenServer.call(__MODULE__, :stats)

  @doc "Wait (tests) until nothing is queued, running or waiting to be tried again, up to `ms`."
  def await_idle(ms \\ 5_000) do
    deadline = System.monotonic_time(:millisecond) + ms
    wait_idle(deadline)
  end

  defp wait_idle(deadline) do
    case GenServer.call(__MODULE__, :idle?) do
      true ->
        :ok

      false ->
        if System.monotonic_time(:millisecond) > deadline do
          :timeout
        else
          Process.sleep(5)
          wait_idle(deadline)
        end
    end
  end

  @doc "Forget the queue and the counter (tests)."
  def reset, do: GenServer.call(__MODULE__, :reset)

  # ---------- The process ----------

  @impl true
  def init(_opts) do
    {:ok, fresh()}
  end

  defp fresh,
    do: %{queue: :queue.new(), size: 0, dropped: 0, busy: nil, later: %{}, warned_at: nil}

  @impl true
  def handle_cast({:push, job}, state), do: {:noreply, state |> enqueue(job) |> run()}

  @impl true
  def handle_call(:stats, _from, state),
    do:
      {:reply,
       %{
         queued: state.size,
         waiting: map_size(state.later),
         dropped: state.dropped,
         busy: state.busy != nil
       }, state}

  def handle_call(:idle?, _from, state),
    do: {:reply, state.size == 0 and state.busy == nil and state.later == %{}, state}

  def handle_call(:reset, _from, state) do
    if state.busy, do: Task.Supervisor.terminate_child(@tasks, elem(state.busy, 1))
    Enum.each(state.later, fn {_, timer} -> Process.cancel_timer(timer) end)
    {:reply, :ok, fresh()}
  end

  @impl true
  def handle_info({ref, result}, %{busy: {ref, _pid, _job}} = state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, %{state | busy: nil} |> finished(result) |> run()}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{busy: {ref, _, _}} = state) do
    # The task died: its job is dropped (its reason is not logged here: it
    # is the task's own crash, already reported by its supervisor).
    {:noreply, %{state | busy: nil} |> run()}
  end

  def handle_info({:overdue, ref}, %{busy: {ref, pid, _}} = state) do
    Process.demonitor(ref, [:flush])
    Task.Supervisor.terminate_child(@tasks, pid)
    {:noreply, %{state | busy: nil} |> run()}
  end

  def handle_info({:again, token, job}, state) do
    case Map.pop(state.later, token) do
      {nil, _} -> {:noreply, state}
      {_timer, later} -> {:noreply, %{state | later: later} |> enqueue(job) |> run()}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp enqueue(state, job) do
    most = Keyword.fetch!(Config.telegram_tuning(), :queue)

    cond do
      # The cap counts what waits to be tried again too.
      state.size + map_size(state.later) < most ->
        %{state | queue: :queue.in(job, state.queue), size: state.size + 1}

      state.size > 0 ->
        {_, queue} = :queue.out(state.queue)
        warn_dropped(%{state | queue: :queue.in(job, queue), dropped: state.dropped + 1})

      true ->
        # Every place is a retry's: the newest job is the one dropped.
        warn_dropped(%{state | dropped: state.dropped + 1})
    end
  end

  defp warn_dropped(state) do
    now = System.monotonic_time(:second)

    if state.warned_at == nil or now - state.warned_at >= 60 do
      Logger.warning(
        "workshop telegram: the outbox is full; the oldest was dropped (#{state.dropped} so far)"
      )

      %{state | warned_at: now}
    else
      state
    end
  end

  defp run(%{busy: nil, size: size} = state) when size > 0 do
    {{:value, job}, queue} = :queue.out(state.queue)
    task = Task.Supervisor.async_nolink(@tasks, fn -> safely(job) end)
    timeout = Keyword.fetch!(Config.telegram_tuning(), :timeout_ms)
    Process.send_after(self(), {:overdue, task.ref}, timeout * 2 + 1_000)
    %{state | queue: queue, size: size - 1, busy: {task.ref, task.pid, job}}
  end

  defp run(state), do: state

  defp finished(state, {:more, jobs}), do: Enum.reduce(jobs, state, &enqueue(&2, &1))

  defp finished(state, {:later, job, ms}) do
    if state.size + map_size(state.later) >= Keyword.fetch!(Config.telegram_tuning(), :queue),
      do: warn_dropped(%{state | dropped: state.dropped + 1}),
      else: later(state, job, ms)
  end

  defp finished(state, _done), do: state

  defp later(state, job, ms) do
    token = make_ref()
    timer = Process.send_after(self(), {:again, token, job}, ms)
    %{state | later: Map.put(state.later, token, timer)}
  end

  # ---------- The work, in a task ----------

  # A job that raises is dropped with one line naming its kind only: no
  # crash report, whose arguments and state could carry what a job holds.
  defp safely(job) do
    work(job)
  rescue
    _ -> failed(job)
  catch
    _, _ -> failed(job)
  end

  defp failed(job) do
    Logger.warning("workshop telegram: a #{elem(job, 0)} job failed and was dropped")
    :done
  end

  @doc false
  # A bell rang: for each owner whose Telegram is on (and only among
  # those it rang for), the entry their bell now shows for it, if it is
  # unread: one message each. The words are the entry's, never more.
  def work({:rang, event}) do
    case Config.public_origin() do
      nil ->
        :done

      origin ->
        {:more,
         for owner <- Store.telegram_owners(),
             entry = entry_for(event, owner.user_id),
             entry != nil and entry.unread == true do
           {:send, owner.user_id, Telegram.text(entry, owner.excerpt, origin), 1}
         end}
    end
  end

  def work({:hello, user_id}) do
    case Config.public_origin() do
      nil ->
        :done

      origin ->
        send_to(user_id, Store.telegram_paired(user_id), Telegram.hello(origin), 1, :hello)
    end
  end

  def work({:send, user_id, text, attempt}),
    do: send_to(user_id, Store.telegram_destination(user_id), text, attempt, :send)

  def work({:hello_retry, user_id, text, attempt}),
    do: send_to(user_id, Store.telegram_paired(user_id), text, attempt, :hello)

  def work(_), do: :done

  defp entry_for({:thread, thread_id, :owners}, user_id), do: Bell.entry(user_id, thread_id)

  defp entry_for({:thread, thread_id, ids}, user_id) when is_list(ids) do
    if user_id in ids, do: Bell.entry(user_id, thread_id)
  end

  defp entry_for({:agent_event, event_id}, user_id), do: Bell.agent_entry(user_id, event_id)
  defp entry_for({:truth_event, event_id}, user_id), do: Bell.truth_entry(user_id, event_id)
  defp entry_for(_, _), do: nil

  # Where it goes is asked again as it leaves: an owner no longer one, a
  # switch turned off, a bot removed, and nothing is sent.
  defp send_to(_user_id, nil, _text, _attempt, _kind), do: :done

  defp send_to(user_id, %{box: box, chat_id: chat_id}, text, attempt, kind) do
    with {:ok, secret} <- Vault.open(user_id, box) do
      answer =
        Store.telegram_call("sendMessage", secret, %{
          chat_id: chat_id,
          text: text,
          link_preview_options: %{is_disabled: true}
        })

      after_send(answer, user_id, text, attempt, kind)
    else
      _ -> :done
    end
  end

  defp after_send({:ok, status, body}, user_id, text, attempt, kind) do
    case Telegram.outcome(status, body) do
      :ok -> :done
      :refused -> refused(user_id)
      {:retry_after, s} -> again(user_id, text, attempt, kind, s)
      :retry -> again(user_id, text, attempt, kind, nil)
      :drop -> :done
    end
  end

  defp after_send({:error, _}, user_id, text, attempt, kind),
    do: again(user_id, text, attempt, kind, nil)

  defp refused(user_id) do
    Store.telegram_refused(user_id, "refused")
    :done
  end

  defp again(user_id, text, attempt, kind, retry_after_s) do
    if attempt >= Keyword.fetch!(Config.telegram_tuning(), :attempts) do
      :done
    else
      job =
        case kind do
          :hello -> {:hello_retry, user_id, text, attempt + 1}
          :send -> {:send, user_id, text, attempt + 1}
        end

      {:later, job, delay(attempt, retry_after_s)}
    end
  end

  @doc """
  How long to wait before the try after `attempt` (1 the first): what a
  429's `retry_after` says, else `backoff_ms` doubled at each try; never
  more than `max_wait_ms`.
  """
  def delay(attempt, retry_after_s) do
    tuning = Config.telegram_tuning()

    wait =
      case retry_after_s do
        s when is_integer(s) and s > 0 -> s * 1_000
        _ -> Keyword.fetch!(tuning, :backoff_ms) * Integer.pow(2, attempt - 1)
      end

    min(wait, Keyword.fetch!(tuning, :max_wait_ms))
  end
end
