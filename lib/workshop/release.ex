defmodule Workshop.Release do
  @moduledoc """
  Granting and revoking a Workshop role from a release, the twins of `mix
  workshop.grant` and `mix workshop.revoke` (docs/workshop.md, "Granting
  and revoking on production"). A dry run unless `dry_run: false`. Run
  them with `rpc`, inside a running node, so the account's open Workshop
  channels on every machine are told at once:

      bin/my_app rpc 'Workshop.Release.grant("alice", role: "owner")'
      # dry run: alice would go from no Workshop role to the Workshop role owner; dry_run: false does it
      bin/my_app rpc 'Workshop.Release.grant("alice", role: "owner", dry_run: false)'
      # alice now has the Workshop role owner (was no Workshop role); open Workshop connections told at once
      bin/my_app rpc 'Workshop.Release.revoke("bob", dry_run: false)'

  `eval` writes the role just the same, but its VM is no node of the
  cluster and runs no PubSub, so the line ends `role written; open
  connections re-check within a minute (run with rpc to drop them at
  once)`.

  Options: `role` ("owner" or "member", grant only), `dry_run` (default
  true), `say` (a function given the line; default `IO.puts/1`),
  `write_hint` (what the dry run says does it), `pubsub` (for tests).
  Answers `{:ok, %{username, from, to, told, no_owner_left}}` or
  `{:error, reason}`. Any number of accounts may be owners. Revoking the
  last owner (or making them a member) is allowed, and both the dry run
  and the write say plainly that no owner remains and no card can then be
  answered.
  """

  alias Workshop.Roles

  def grant(username, opts) when is_binary(username) and is_list(opts) do
    role(:grant, username, Keyword.get(opts, :role), opts)
  end

  def revoke(username, opts \\ []) when is_binary(username) and is_list(opts) do
    role(:revoke, username, nil, opts)
  end

  defp role(task, username, role, opts) do
    write? = Keyword.get(opts, :dry_run, true) == false
    say = Keyword.get(opts, :say, &IO.puts/1)
    role_opts = Keyword.take(opts, [:pubsub])

    result =
      in_repo(fn ->
        if task == :grant,
          do: Roles.grant(username, role, write?, role_opts),
          else: Roles.revoke(username, write?, role_opts)
      end)

    case result do
      {:ok, %{username: name, from: from, to: to, told: told} = done} ->
        no_owner? = Map.get(done, :no_owner_left, false)

        say.(
          if write? do
            "#{name} now has #{role_words(to)} (was #{role_words(from)}); " <>
              if(told,
                do: "open Workshop connections told at once",
                else:
                  "role written; open connections re-check within a minute " <>
                    "(run with rpc to drop them at once)"
              ) <>
              if(no_owner?,
                do: ". No owner remains: no card can be answered until one is granted",
                else: ""
              )
          else
            "dry run: #{name} would go from #{role_words(from)} to #{role_words(to)}; " <>
              if(no_owner?,
                do: "no owner would remain, and no card could be answered until one is granted; ",
                else: ""
              ) <>
              Keyword.get(opts, :write_hint, "dry_run: false") <> " does it"
          end
        )

      {:error, :no_such_account} ->
        say.("No account is called #{username}")

      {:error, :bad_role} ->
        say.("The role is owner or member")
    end

    result
  end

  defp role_words(nil), do: "no Workshop role"
  defp role_words(role), do: "the Workshop role #{role}"

  # The repo for one task: the running one under `rpc` (the app is
  # started there; leave its pool alone), else started for the task and
  # stopped after (`eval`).
  defp in_repo(fun) do
    repo = Workshop.Config.repo()

    if Process.whereis(repo) do
      fun.()
    else
      Application.load(:workshop)
      {:ok, result, _} = Ecto.Migrator.with_repo(repo, fn _ -> fun.() end)
      result
    end
  end
end
