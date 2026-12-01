defmodule Workshop.Web.AgentDoor do
  @moduledoc """
  The door to the Workshop's agent API (`<path>/agent/*`, docs/workshop.md,
  "The security model"): a bearer token in the `Authorization` header,
  never a cookie, a URL or a query string, compared in constant time
  (`Plug.Crypto.secure_compare/2`) against `WORKSHOP_AGENT_TOKEN`. With the
  variable unset or shorter than 32 bytes, or a missing or wrong token,
  every route answers as an unknown address: the API does not exist. Past
  the minute's budget (per address, then per token), 429. The rule is
  `Workshop.Handlers.Agent.admit/4`; this reads the header, the
  environment and the address, and writes the answer.

  The token is never logged here, and Phoenix logs no request headers. A
  host that reports errors elsewhere scrubs `authorization` there.
  """

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    header =
      case Plug.Conn.get_req_header(conn, "authorization") do
        [value | _] -> value
        [] -> nil
      end

    case Workshop.Handlers.Agent.admit(
           configured(),
           header,
           Workshop.SourceKey.of(conn),
           &Plug.Crypto.secure_compare/2
         ) do
      :ok -> conn
      {:error, {:not_found, _}} -> Workshop.Web.Door.unknown!(conn)
      {:error, error} -> Workshop.Web.Reply.refuse(conn, error)
    end
  end

  @doc """
  The configured token, or nil when unset or empty: `WORKSHOP_AGENT_TOKEN`
  from the environment, read on every request. A dev server
  (`config :workshop, dev_agent_token: ...` in the host's config/dev.exs
  only) has a fixed one when the environment names none; no other
  environment may configure it.
  """
  def configured do
    case System.get_env(Workshop.Config.token_env()) || Workshop.Config.dev_agent_token() do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end
end
