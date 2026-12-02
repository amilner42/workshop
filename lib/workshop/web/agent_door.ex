defmodule Workshop.Web.AgentDoor do
  @moduledoc """
  The door to the Workshop's agent API (`<path>/agent/*`, docs/workshop.md,
  "The security model", "Agents"): a bearer token in the `Authorization`
  header, never a cookie, a URL or a query string. The token is the
  deployer's when it equals `WORKSHOP_AGENT_TOKEN` (compared in constant
  time, `Plug.Crypto.secure_compare/2`), or an active builder's when its
  sha256 is a minted agent's (that hash compared in constant time too).
  With the variable unset or shorter than 32 bytes every route answers as
  an unknown address for every token, minted ones included: the API does
  not exist. So does a missing, wrong or revoked token. Past the minute's
  budget (per address, then per agent), 429. The rule is
  `Workshop.Handlers.Agent.admit/4`; this reads the header, the
  environment and the address, names the agent on the conn
  (`conn.private.workshop_agent`) and writes the answer.

  Default deny by kind: a route admits a builder only when it is marked
  `workshop_agent_kinds: :both` or `:builder` (and a `:builder` route
  refuses the deployer); every other agent route, marked `:deployer` or
  not marked at all, is the deployer's, and a builder is refused it here,
  403, before its body is read (an upload's slot is never taken for it).
  The handler asks again.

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
      {:ok, agent} ->
        case kind_gate(conn.private, agent) do
          :ok -> Plug.Conn.put_private(conn, :workshop_agent, agent)
          {:error, error} -> Workshop.Web.Reply.refuse(conn, error)
        end

      {:error, {:not_found, _}} ->
        Workshop.Web.Door.unknown!(conn)

      {:error, error} ->
        Workshop.Web.Reply.refuse(conn, error)
    end
  end

  # Default deny: a builder only where the route says it may.
  defp kind_gate(%{workshop_agent_kinds: :both}, _agent), do: :ok

  defp kind_gate(%{workshop_agent_kinds: :builder}, agent),
    do: Workshop.Handlers.Agent.builder_only(agent)

  defp kind_gate(_private, agent), do: Workshop.Handlers.Agent.deployer_only(agent)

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
