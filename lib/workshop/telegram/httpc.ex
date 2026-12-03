defmodule Workshop.Telegram.Httpc do
  @moduledoc """
  The built-in Telegram client (`Workshop.Telegram.Http`), on OTP's
  `:httpc` (in `:inets`) and `:ssl`, so the library needs no HTTP
  dependency:

    * Only `https://api.telegram.org`, a constant: nothing from a request
      or a row names the scheme, host or port, and redirects are not
      followed.
    * TLS verified: `verify_peer` against the operating system's trust
      store (`:public_key.cacerts_get/0`), the host name checked as HTTPS
      does, TLS 1.2 or 1.3 only. A machine with no trust store answers
      `{:error, :network}`: it fails closed.
    * The token is put in the path only after it matches
      `Workshop.Telegram.token?/1`; the request runs in its own profile
      (`:workshop_telegram`), with short timeouts, never verbose.
    * Every failure is an atom: no error tuple, exception message or
      stacktrace carries the address (and so the token) out of here.
  """

  @behaviour Workshop.Telegram.Http

  alias Workshop.Telegram.Secret

  @base "https://api.telegram.org"
  @host ~c"api.telegram.org"
  @profile :workshop_telegram

  @doc "The httpc profile the library's calls run in (started by the library's application)."
  def profile, do: @profile

  @impl true
  def call(method, %Secret{value: token}, params, timeout_ms)
      when is_map(params) and is_integer(timeout_ms) and timeout_ms > 0 do
    if method in Workshop.Telegram.Http.methods() and Workshop.Telegram.token?(token) do
      request(method, token, params, timeout_ms)
    else
      {:error, :bad_answer}
    end
  end

  defp request(method, token, params, timeout_ms) do
    url = String.to_charlist(@base <> "/bot" <> token <> "/" <> method)
    body = Jason.encode!(params)

    http_options = [
      timeout: timeout_ms,
      connect_timeout: min(timeout_ms, 5_000),
      autoredirect: false,
      ssl: ssl_options()
    ]

    case :httpc.request(
           :post,
           {url, [{~c"accept", ~c"application/json"}], ~c"application/json", body},
           http_options,
           [body_format: :binary],
           @profile
         ) do
      {:ok, {{_, status, _}, _headers, answer}} when is_integer(status) ->
        case Jason.decode(answer) do
          {:ok, %{} = json} -> {:ok, status, json}
          _ -> {:error, :bad_answer}
        end

      {:error, reason} ->
        {:error, failure(reason)}

      _ ->
        {:error, :network}
    end
  rescue
    _ -> {:error, :network}
  catch
    _, _ -> {:error, :network}
  end

  defp failure(:timeout), do: :timeout
  defp failure({:failed_connect, _}), do: :network
  defp failure(_), do: :network

  defp ssl_options do
    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: @host,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)],
      versions: [:"tlsv1.3", :"tlsv1.2"],
      depth: 4
    ]
  end
end
