defmodule Workshop.Telegram.Redact do
  @moduledoc """
  A last guard on the node's logging, for the one place a bot token could
  still reach a log: Telegram's Bot API puts the token in the address's
  path, and OTP's `:httpc` keeps the address in its own processes, whose
  crash report (rare: a client process dying mid-request) would print
  their state. The library's own code never logs a token, an address
  holding one, or an error carrying either (`Workshop.Telegram.Httpc`);
  this filter covers what is not the library's code.

  A primary `:logger` filter, installed once by the library's application:
  an event at `:warning` or above, that is a plain string or comes from
  the HTTP stack (`:httpc`, `:inets`, `:ssl`), whose text holds
  `bot<digits>:<token>` is rewritten with the token replaced by
  `[REDACTED]`. Every other event passes untouched and unformatted (a huge
  report from elsewhere costs a few pattern matches), and below
  `:warning` nothing is looked at.
  """

  @id :workshop_telegram_redact
  @pattern ~r/bot[0-9]{3,20}:[A-Za-z0-9_-]{20,}/
  @levels [:warning, :error, :critical, :alert, :emergency]

  @doc "Install the filter (idempotent)."
  def install do
    case :logger.add_primary_filter(@id, {&__MODULE__.filter/2, []}) do
      :ok -> :ok
      {:error, {:already_exist, _}} -> :ok
      _ -> :ok
    end
  end

  @doc false
  # Only events that can hold the address: a plain string (a binary
  # scan, cheap at any size), or an event from the HTTP stack (`:httpc`,
  # `:inets`, `:ssl`, by its `mfa`, its domain, or a crash or supervisor
  # report naming one of their processes). Any other report, however
  # large, passes untouched and unformatted. Whatever goes wrong in here
  # (a raise, a throw, an exit from someone's `Inspect`) passes the event
  # as it is: `:logger` removes a filter that crashes, and this one must
  # stay.
  def filter(%{level: level, msg: msg} = event, _extra) when level in @levels do
    case msg do
      {:string, chardata} ->
        redacted(event, IO.chardata_to_string(chardata))

      _ ->
        if http_stack?(event), do: redacted(event, text(msg)), else: event
    end
  catch
    _, _ -> event
  end

  def filter(event, _extra), do: event

  defp redacted(event, text) do
    if is_binary(text) and Regex.match?(@pattern, text),
      do: %{event | msg: {:string, redact(text)}},
      else: event
  end

  @http ["httpc", "inets", "ssl", "tls_", "dtls_", "ssl_"]

  defp http_stack?(event) do
    meta = Map.get(event, :meta, %{})

    http_mfa?(Map.get(meta, :mfa)) or
      Enum.any?(List.wrap(Map.get(meta, :domain)), &(&1 in [:ssl, :inets, :httpc])) or
      http_report?(event.msg)
  end

  defp http_mfa?({mod, _, _}) when is_atom(mod), do: http_module?(mod)
  defp http_mfa?(_), do: false

  defp http_module?(mod) when is_atom(mod) do
    name = Atom.to_string(mod)
    Enum.any?(@http, &String.starts_with?(name, &1))
  end

  defp http_module?(_), do: false

  # A crash report's first part says which process: its initial call or
  # registered name. A supervisor report names its supervisor.
  defp http_report?({:report, %{label: {:proc_lib, :crash}, report: [info | _]}})
       when is_list(info) do
    case List.keyfind(info, :initial_call, 0) do
      {:initial_call, {mod, _, _}} -> http_module?(mod)
      _ -> false
    end or
      case List.keyfind(info, :registered_name, 0) do
        {:registered_name, name} when is_atom(name) -> http_module?(name)
        _ -> false
      end
  end

  defp http_report?({:report, %{label: {:supervisor, _}, report: report}}) when is_list(report) do
    case List.keyfind(report, :supervisor, 0) do
      {:supervisor, {:local, name}} -> http_module?(name)
      {:supervisor, name} when is_atom(name) -> http_module?(name)
      _ -> false
    end
  end

  defp http_report?(_), do: false

  @doc "The text with every bot token replaced."
  def redact(text) when is_binary(text), do: Regex.replace(@pattern, text, "bot[REDACTED]")

  defp text({:report, report}),
    do: inspect(report, limit: :infinity, printable_limit: :infinity)

  defp text({format, args}) when is_list(args),
    do: format |> :io_lib.format(args) |> IO.chardata_to_string()

  defp text(_), do: nil
end
