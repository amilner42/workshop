defmodule Workshop.Config do
  @moduledoc """
  The host's settings for the Workshop (docs/host.md, "Config"):

      config :workshop,
        repo: MyApp.Repo,               # required
        pubsub: MyApp.PubSub,           # required: the endpoint's PubSub server
        host: MyApp.WorkshopHost,       # required: a `Workshop.Host`
        path: "/papi/workshop",         # where the routes are mounted
        page_path: "/workshop",         # where the host serves the page (the bell's links)
        client_ip_header: nil,          # e.g. "fly-client-ip": a proxy's one trusted header
        not_found: nil,                 # {Mod, :fun}: fun.(conn) answers an unknown address
        build_sha_env: "WORKSHOP_BUILD_SHA",
        dev_agent_token: nil,           # config/dev.exs ONLY
        online_window_s: 60             # an agent seen this recently is online

  The agent token is never configured here: it is read from the
  environment, `WORKSHOP_AGENT_TOKEN`, on every request.
  """

  def repo, do: fetch!(:repo)
  def pubsub, do: fetch!(:pubsub)
  def host, do: fetch!(:host)

  def path, do: Application.get_env(:workshop, :path, "/papi/workshop")
  def page_path, do: Application.get_env(:workshop, :page_path, "/workshop")
  def client_ip_header, do: Application.get_env(:workshop, :client_ip_header)
  def not_found, do: Application.get_env(:workshop, :not_found)

  @doc "The environment variable that names the commit this build was made from."
  def build_sha_env, do: Application.get_env(:workshop, :build_sha_env, "WORKSHOP_BUILD_SHA")

  @doc """
  How recently an agent's loop must have checked in to be online, in
  seconds (default 60). Host config only: no request can set it.
  """
  def online_window_s do
    case Application.get_env(:workshop, :online_window_s, 60) do
      n when is_integer(n) and n > 0 -> n
      _ -> 60
    end
  end

  @doc "The environment variable that holds the agent's token."
  def token_env, do: "WORKSHOP_AGENT_TOKEN"

  @doc "A fixed token for a dev server only (config/dev.exs), used when the environment names none."
  def dev_agent_token, do: Application.get_env(:workshop, :dev_agent_token)

  defp fetch!(key) do
    case Application.get_env(:workshop, key) do
      nil -> raise ArgumentError, "config :workshop, #{key}: ... is required (docs/host.md)"
      value -> value
    end
  end
end
