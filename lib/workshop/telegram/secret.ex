defmodule Workshop.Telegram.Secret do
  @moduledoc """
  A bot token in hand: wrapped the moment it is read from a request or
  unsealed, so that nothing that inspects it (a crash report, a
  stacktrace's arguments, a log line, `IO.inspect`) ever prints it. It
  has no `String.Chars`: interpolating one raises, and the error inspects
  it, redacted. Only `Workshop.Telegram.Vault` and the HTTP client read
  `value`.
  """

  @derive {Inspect, except: [:value]}
  @enforce_keys [:value]
  defstruct [:value]

  @type t :: %__MODULE__{value: String.t()}

  def new(value) when is_binary(value), do: %__MODULE__{value: value}
end
