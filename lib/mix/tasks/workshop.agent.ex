defmodule Mix.Tasks.Workshop.Agent do
  @shortdoc "Mint, revoke or list the Workshop's builder agents (dry run unless --write)"
  @moduledoc """
  A builder agent works for one person who holds a Workshop role: it owns
  the threads that person starts, and it may read, write there and hand
  its work over, but never ship (docs/workshop.md, "Agents"). Only this
  task (and its release twins) mints or revokes one.

      mix workshop.agent mint bo           # dry run
      mix workshop.agent mint bo --write   # prints the token, this once
      mix workshop.agent revoke bo --write
      mix workshop.agent list

  The username is `users.name`, in any case. A builder has no name of its
  own: it is shown as "<username>'s agent", the username as it is now.
  Release twins:
  `Workshop.Release.mint_agent/2`, `revoke_agent/2`, `agents/1`.
  """
  use Mix.Task

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: [write: :boolean]) do
      {opts, ["mint", username], []} ->
        Mix.Task.run("app.start")

        Workshop.Release.mint_agent(username,
          dry_run: Keyword.get(opts, :write, false) == false,
          write_hint: "--write",
          say: &say/1
        )

      {opts, ["revoke", username], []} ->
        Mix.Task.run("app.start")

        Workshop.Release.revoke_agent(username,
          dry_run: Keyword.get(opts, :write, false) == false,
          write_hint: "--write",
          say: &say/1
        )

      {[], ["list"], []} ->
        Mix.Task.run("app.start")
        Workshop.Release.agents(say: &say/1)

      _ ->
        Mix.raise(
          "Usage: mix workshop.agent mint <username> [--write] | " <>
            "revoke <username> [--write] | list"
        )
    end
  end

  defp say(line), do: Mix.shell().info(line)
end
