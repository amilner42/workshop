defmodule Workshop.Telegram.Http do
  @moduledoc """
  How the library speaks to Telegram's Bot API: one call, one of three
  methods, with a token in hand and JSON parameters, answering the status
  and the decoded JSON body, or why there is none.

  The built-in client is `Workshop.Telegram.Httpc` (OTP's `:httpc`,
  certificate and host name verified). A test names a stand-in with
  `config :workshop, telegram_http: MyStub`; nothing a request says can
  change where a call goes: the address is the client's constant, and the
  token is checked against a strict pattern before it is put in a path.
  A client never logs, never raises with the address or the token in its
  message, and answers every failure as one of the atoms below.
  """

  alias Workshop.Telegram.Secret

  @type method :: String.t()
  @type answer :: {:ok, 100..599, map()} | {:error, :timeout | :network | :bad_answer}

  @callback call(method(), Secret.t(), params :: map(), timeout_ms :: pos_integer()) :: answer()

  @doc "The only methods the library calls."
  def methods, do: ["getMe", "getUpdates", "sendMessage"]
end
