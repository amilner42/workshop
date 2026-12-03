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

      {:error, :one_owner_index} ->
        say.(one_owner_sentence())
    end

    result
  end

  @doc """
  What a second owner's grant answers while the host keeps v1's one-owner
  index (docs/host.md, "Keeping one owner").
  """
  def one_owner_sentence do
    "This Workshop allows one owner at most (it keeps the users_one_workshop_owner index): " <>
      "make the owner a member first, or allow several owners with a migration calling " <>
      "Workshop.Migration.allow_several_owners()"
  end

  @doc """
  Mint a builder agent for the account `username` names
  (docs/workshop.md, "Agents"); it is shown as "<username>'s agent", from
  the username as it is at each read. A dry run unless `dry_run: false`. The
  written line carries the token, this once: it is never stored (only its
  sha256) and never shown again. A production write: an owner's card first.

      bin/my_app rpc 'Workshop.Release.mint_agent("bo")'
      # dry run: would mint a builder agent "bo's agent" for bo; ... dry_run: false does it
      bin/my_app rpc 'Workshop.Release.mint_agent("bo", dry_run: false)'
      # minted builder agent 3 "bo's agent" for bo. Its token, shown this once (...): wsa_...

  Options: `dry_run` (default true), `say`, `write_hint`.
  Answers `{:ok, %{username, name, id, token}}` or `{:error, reason}`.
  """
  def mint_agent(username, opts \\ []) when is_binary(username) and is_list(opts) do
    write? = Keyword.get(opts, :dry_run, true) == false
    say = Keyword.get(opts, :say, &IO.puts/1)
    result = in_repo(fn -> Workshop.Agents.mint(username, write?) end)

    case result do
      {:ok, %{username: who, name: name, id: id, token: token}} when write? ->
        say.(
          "minted builder agent #{id} #{inspect(name)} for #{who}. Its token, shown this once " <>
            "(put it in the builder's workshop.env; it is never shown again): #{token}"
        )

      {:ok, %{username: who, name: name}} ->
        say.(
          "dry run: would mint a builder agent #{inspect(name)} for #{who}; the threads #{who} " <>
            "starts from then on would be its; " <>
            Keyword.get(opts, :write_hint, "dry_run: false") <> " does it"
        )

      {:error, reason} ->
        say.(agent_refusal(reason, username))
    end

    result
  end

  @doc """
  Revoke the agent of the account `username` names. A dry run unless
  `dry_run: false`. Its token stops at once; its threads are the
  deployer's from then on.

      bin/my_app rpc 'Workshop.Release.revoke_agent("bo", dry_run: false)'
      # revoked agent 3 "bo's agent" of bo; its token no longer opens anything, and its 4 threads are the deployer's

  Answers `{:ok, %{username, name, id, threads}}` or `{:error, reason}`.
  """
  def revoke_agent(username, opts \\ []) when is_binary(username) and is_list(opts) do
    write? = Keyword.get(opts, :dry_run, true) == false
    say = Keyword.get(opts, :say, &IO.puts/1)
    result = in_repo(fn -> Workshop.Agents.revoke(username, write?) end)

    case result do
      {:ok, %{username: who, name: name, id: id, threads: n}} ->
        say.(
          if write? do
            "revoked agent #{id} #{inspect(name)} of #{who}; its token no longer opens anything, " <>
              "and its #{n} threads are the deployer's"
          else
            "dry run: would revoke agent #{id} #{inspect(name)} of #{who}; its #{n} threads would be " <>
              "the deployer's; " <> Keyword.get(opts, :write_hint, "dry_run: false") <> " does it"
          end
        )

      {:error, reason} ->
        say.(agent_refusal(reason, username))
    end

    result
  end

  @doc "Every agent ever minted, one line each (`say`), newest first. Reads only."
  def agents(opts \\ []) do
    say = Keyword.get(opts, :say, &IO.puts/1)
    listed = in_repo(&Workshop.Store.agents/0)

    if listed == [], do: say.("no agents minted: the deployer (the configured token) alone")

    for a <- listed do
      state =
        cond do
          a.revoked -> "revoked"
          a.active -> "active"
          true -> "inactive (its person holds no role)"
        end

      say.(
        "#{a.id} #{inspect(a.name)} #{a.kind} for #{a.person || "a deleted account"}: " <>
          "#{state}, #{a.threads} threads"
      )
    end

    {:ok, listed}
  end

  defp agent_refusal(:no_such_account, username), do: "No account is called #{username}"

  defp agent_refusal(:no_role, username),
    do: "#{username} holds no Workshop role: grant one first"

  defp agent_refusal(:has_agent, username),
    do: "#{username} already has an agent: revoke it first"

  defp agent_refusal(:no_agent, username), do: "#{username} has no agent"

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
