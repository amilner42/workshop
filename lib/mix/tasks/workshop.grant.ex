defmodule Mix.Tasks.Workshop.Grant do
  @shortdoc "Give an account the Workshop, owner or member (dry run unless --write)"
  @moduledoc """
  The Workshop exists only for accounts with a role (`users.workshop_role`), and
  only this task (and its release twin) gives one: `owner` (answers
  approval cards; any number of accounts may be owners, and an app that
  wants a single owner grants one) or `member`. Making the last owner a
  member is allowed, and the answer says no owner remains.

      mix workshop.grant alice --role owner            # dry run
      mix workshop.grant alice --role owner --write
      mix workshop.grant bob --role member --write

  The username is `users.name`, in any case.
  Release twin: `Workshop.Release.grant/2`. Undo: `mix workshop.revoke`.
  """
  use Mix.Task

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: [role: :string, write: :boolean]) do
      {opts, [username], []} ->
        if !opts[:role], do: Mix.raise("Say the role: --role owner|member")
        Mix.Task.run("app.start")

        Workshop.Release.grant(username,
          role: opts[:role],
          dry_run: Keyword.get(opts, :write, false) == false,
          write_hint: "--write",
          say: fn line -> Mix.shell().info(line) end
        )

      _ ->
        Mix.raise("Usage: mix workshop.grant <username> --role owner|member [--write]")
    end
  end
end
