defmodule Workshop.Application do
  @moduledoc false
  # The Workshop's per-node processes: the rate limiter's table, the
  # upload slots and the presence writes' throttle. Nothing here needs the host's repo or PubSub, so it
  # starts before the host's own tree.
  use Application

  @impl true
  def start(_type, _args) do
    Workshop.SourceKey.boot!()

    Supervisor.start_link([Workshop.Limiter, Workshop.UploadSlots, Workshop.Presence],
      strategy: :one_for_one,
      name: Workshop.Supervisor
    )
  end
end
