defmodule Workshop.TestStore do
  @moduledoc false
  # The handlers' IO in the tests: every function of Workshop.Store,
  # unless the calling process overrides it (`stub/2`), or has made the
  # store strict (`strict/0`), where anything not stubbed raises -- so a
  # test can say "a refusal reaches no Workshop IO".

  for {name, arity} <- Workshop.Store.__info__(:functions) do
    args = Macro.generate_arguments(arity, __MODULE__)

    def unquote(name)(unquote_splicing(args)) do
      case Process.get({__MODULE__, unquote(name)}) do
        fun when is_function(fun, unquote(arity)) ->
          fun.(unquote_splicing(args))

        _ ->
          if Process.get({__MODULE__, :strict}),
            do: raise("stub workshop.#{unquote(name)}"),
            else: Workshop.Store.unquote(name)(unquote_splicing(args))
      end
    end
  end

  def stub(name, fun), do: Process.put({__MODULE__, name}, fun)
  def strict, do: Process.put({__MODULE__, :strict}, true)
end
