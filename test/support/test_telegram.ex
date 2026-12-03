defmodule Workshop.TestTelegram do
  @moduledoc false
  # Telegram, as the tests have it: no network, ever. Every call is
  # recorded; each method answers what the test arranged (`answer/2`), or
  # by default a bot named "test_bot", the updates the test put
  # (`put_updates/1`), and a sent message.
  @behaviour Workshop.Telegram.Http

  @table :workshop_test_telegram

  def secret, do: String.duplicate("the-host-secret-for-tests-only-", 2)

  def reset do
    table()
    :ets.delete_all_objects(@table)
    :ok
  end

  def answer(method, fun) when is_function(fun, 1),
    do: :ets.insert(table(), {{:answer, method}, fun})

  def put_updates(updates), do: :ets.insert(table(), {:updates, updates})

  @doc "Every call, oldest first: `{method, secret, params}`."
  def calls do
    table()
    |> :ets.match_object({{:call, :_}, :_})
    |> Enum.sort()
    |> Enum.map(fn {_, call} -> call end)
  end

  def sends, do: for({"sendMessage", _, params} <- calls(), do: params)

  @impl true
  def call(method, %Workshop.Telegram.Secret{} = secret, params, _timeout_ms) do
    :ets.insert(table(), {{:call, System.unique_integer([:monotonic])}, {method, secret, params}})

    case :ets.lookup(table(), {:answer, method}) do
      [{_, fun}] -> fun.(params)
      [] -> default(method)
    end
  end

  defp default("getMe"),
    do: {:ok, 200, %{"ok" => true, "result" => %{"is_bot" => true, "username" => "test_bot"}}}

  defp default("getUpdates") do
    updates =
      case :ets.lookup(table(), :updates) do
        [{_, u}] -> u
        [] -> []
      end

    {:ok, 200, %{"ok" => true, "result" => updates}}
  end

  defp default("sendMessage"), do: {:ok, 200, %{"ok" => true, "result" => %{"message_id" => 1}}}

  defp table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:set, :public, :named_table])
        rescue
          ArgumentError -> @table
        end

      _ ->
        @table
    end
  end
end

defmodule Workshop.TestHostile do
  @moduledoc false
  # A term whose inspection raises, throws or exits: the log guard must
  # pass it on and stay installed (test/workshop/web/telegram_test.exs).
  defstruct [:how]

  defimpl Inspect do
    def inspect(%{how: :raise}, _), do: raise("no")
    def inspect(%{how: :throw}, _), do: throw(:no)
    def inspect(%{how: :exit}, _), do: exit(:no)
  end
end
