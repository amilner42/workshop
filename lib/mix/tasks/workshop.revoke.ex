defmodule Mix.Tasks.Workshop.Revoke do
  @shortdoc "Take the Workshop from an account (dry run unless --write)"
  @moduledoc """
  Take an account's Workshop role: the Workshop no longer exists for it
  from its next request, and its open channels leave at once. Revoking the
  last owner is allowed; the dry run and the write both say that no owner
  remains, and that no card can be answered until one is granted.

      mix workshop.revoke bob            # dry run
      mix workshop.revoke bob --write

  Release twin: `Workshop.Release.revoke/2`.
  """
  use Mix.Task

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: [write: :boolean]) do
      {opts, [username], []} ->
        Mix.Task.run("app.start")

        Workshop.Release.revoke(username,
          dry_run: Keyword.get(opts, :write, false) == false,
          write_hint: "--write",
          say: fn line -> Mix.shell().info(line) end
        )

      _ ->
        Mix.raise("Usage: mix workshop.revoke <username> [--write]")
    end
  end
end
