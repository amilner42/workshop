defmodule Workshop.Application do
  @moduledoc false
  # The Workshop's per-node processes: the rate limiter's table, the
  # upload slots, the presence writes' throttle and the Telegram outbox. Nothing here needs the host's repo or PubSub, so it
  # starts before the host's own tree.
  use Application

  @impl true
  def start(_type, _args) do
    Workshop.SourceKey.boot!()
    # The owners' Telegram (docs/workshop.md, "Telegram"): its own httpc
    # profile, and the log guard for a bot token in an address.
    Workshop.Telegram.Redact.install()
    start_httpc_profile()

    Supervisor.start_link(
      [
        Workshop.Limiter,
        Workshop.UploadSlots,
        Workshop.Docs.SearchSlots,
        Workshop.Presence,
        {Task.Supervisor, name: Workshop.Telegram.Tasks},
        {Task.Supervisor, name: Workshop.Queries.Tasks},
        Workshop.Queries.Runs,
        Workshop.Telegram.Outbox
      ],
      strategy: :one_for_one,
      name: Workshop.Supervisor
    )
  end

  defp start_httpc_profile do
    case :inets.start(:httpc, profile: Workshop.Telegram.Httpc.profile()) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
      _ -> :ok
    end
  end
end
