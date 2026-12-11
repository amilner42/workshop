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
        online_window_s: 60,            # an agent seen this recently is online
        public_origin: nil,             # "https://app.example.com": the links an owner's Telegram carries
        encryption_secret: nil,         # {Mod, :fun, args}: at least 32 bytes; seals the owners' bot tokens
        telegram_http: Workshop.Telegram.Httpc,  # tests only: a stand-in that never calls out
        search_language: "english"      # the docs search's text search configuration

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

  @doc """
  The host's public origin (`scheme://host[:port]`, no path), from which
  an owner's Telegram builds its links (docs/host.md, "Telegram"): a
  string, or `{Mod, :fun, args}` answering one. Never the request's Host
  header. nil (unset, or not an `https://` origin, or `http://` other
  than to localhost) turns Telegram off.
  """
  def public_origin do
    case Application.get_env(:workshop, :public_origin) do
      {m, f, a} when is_atom(m) and is_atom(f) and is_list(a) -> origin(apply(m, f, a))
      value -> origin(value)
    end
  end

  defp origin(value) when is_binary(value) do
    case URI.new(value) do
      {:ok, %URI{scheme: scheme, host: host, userinfo: nil, query: nil, fragment: nil} = uri}
      when is_binary(host) and host != "" and uri.path in [nil, "", "/"] ->
        local? = host in ["localhost", "127.0.0.1"]

        if scheme == "https" or (scheme == "http" and local?),
          do: URI.to_string(%{uri | path: nil}),
          else: nil

      _ ->
        nil
    end
  end

  defp origin(_), do: nil

  @doc """
  The host's secret the owners' bot tokens are sealed under, at least 32
  bytes: `config :workshop, encryption_secret: {Mod, :fun, args}` (read
  when needed, never stored in config as the bytes). nil when unset or
  too short: Telegram is then off.
  """
  def encryption_secret do
    case Application.get_env(:workshop, :encryption_secret) do
      {m, f, a} when is_atom(m) and is_atom(f) and is_list(a) ->
        case apply(m, f, a) do
          secret when is_binary(secret) and byte_size(secret) >= 32 -> secret
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc "How the library calls Telegram (`Workshop.Telegram.Http`): the built-in client unless a test names a stand-in."
  def telegram_http, do: Application.get_env(:workshop, :telegram_http, Workshop.Telegram.Httpc)

  @doc "The outbox's tuning (`Workshop.Telegram.Outbox`); tests shorten the waits."
  def telegram_tuning do
    Keyword.merge(
      [queue: 500, attempts: 4, backoff_ms: 1_000, max_wait_ms: 60_000, timeout_ms: 8_000],
      Application.get_env(:workshop, :telegram_tuning, [])
    )
  end

  @doc "The environment variable that holds the agent's token."
  def token_env, do: "WORKSHOP_AGENT_TOKEN"

  @doc "A fixed token for a dev server only (config/dev.exs), used when the environment names none."
  def dev_agent_token, do: Application.get_env(:workshop, :dev_agent_token)

  # Postgres's built-in text search configurations (every one shipped
  # since Postgres 13); nothing else is ever handed to the database.
  @search_languages ~w(simple arabic danish dutch english finnish french german greek
                       hungarian indonesian irish italian lithuanian nepali norwegian
                       portuguese romanian russian spanish swedish tamil turkish)

  @doc "The text search configurations `search_language` may name."
  def search_languages, do: @search_languages

  @doc """
  The docs search's text search configuration (docs/host.md, "Config";
  default `"english"`): how words are stemmed and which are stop words.
  One of `search_languages/0`, else it raises: a host's typo is said at
  the first search, never passed to the database.
  """
  def search_language do
    case Application.get_env(:workshop, :search_language, "english") do
      lang when lang in @search_languages ->
        lang

      other ->
        raise ArgumentError,
              "config :workshop, search_language: #{inspect(other)} is not one of " <>
                Enum.join(@search_languages, ", ")
    end
  end

  defp fetch!(key) do
    case Application.get_env(:workshop, key) do
      nil -> raise ArgumentError, "config :workshop, #{key}: ... is required (docs/host.md)"
      value -> value
    end
  end
end
