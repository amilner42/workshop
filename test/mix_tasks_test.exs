defmodule Workshop.MixTasksTest do
  @moduledoc """
  `mix workshop.grant`, `mix workshop.revoke` and `mix workshop.agent`: a
  dry run unless --write.
  """
  use Workshop.DataCase, async: false

  setup do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
  end

  defp role_of(id) do
    [[role]] = Repo.query!("SELECT workshop_role FROM users WHERE id = $1::text::uuid", [id]).rows
    role
  end

  test "grant and revoke, dry runs first" do
    user = account(nil)
    Mix.Tasks.Workshop.Grant.run([user.name, "--role", "member"])
    assert_received {:mix_shell, :info, ["dry run: " <> _]}
    assert role_of(user.id) == nil
    Mix.Tasks.Workshop.Grant.run([user.name, "--role", "member", "--write"])
    assert_received {:mix_shell, :info, [line]}
    assert line =~ "now has the Workshop role member (was no Workshop role)"
    assert role_of(user.id) == "member"
    Mix.Tasks.Workshop.Revoke.run([user.name, "--write"])
    assert role_of(user.id) == nil
    assert_raise Mix.Error, fn -> Mix.Tasks.Workshop.Grant.run([user.name]) end
    assert_raise Mix.Error, fn -> Mix.Tasks.Workshop.Revoke.run([]) end
  end

  test "a second owner with --write; revoking the last owner says no owner remains" do
    first = account("owner")
    second = account(nil)
    Mix.Tasks.Workshop.Grant.run([second.name, "--role", "owner", "--write"])
    assert_received {:mix_shell, :info, [line]}
    assert line =~ "now has the Workshop role owner (was no Workshop role)"
    assert role_of(first.id) == "owner"
    assert role_of(second.id) == "owner"

    Mix.Tasks.Workshop.Revoke.run([first.name, "--write"])
    assert_received {:mix_shell, :info, [line]}
    refute line =~ "No owner"

    Mix.Tasks.Workshop.Revoke.run([second.name])
    assert_received {:mix_shell, :info, [dry]}

    assert dry =~
             "no owner would remain, and no card could be answered until one is granted; --write does it"

    assert role_of(second.id) == "owner"

    Mix.Tasks.Workshop.Revoke.run([second.name, "--write"])
    assert_received {:mix_shell, :info, [done]}
    assert done =~ "No owner remains: no card can be answered until one is granted"
    assert role_of(second.id) == nil
  end

  test "while the host keeps v1's one-owner index, a second owner is refused with a sentence" do
    first = account("owner")
    second = account("member")

    # As a host that kept it (docs/host.md, "Keeping one owner"); the
    # sandbox rolls it back with the test.
    Repo.query!(
      "CREATE UNIQUE INDEX users_one_workshop_owner ON users (workshop_role) " <>
        "WHERE workshop_role = 'owner'",
      []
    )

    assert Workshop.Roles.grant(second.name, "owner", false) == {:error, :one_owner_index}
    assert Workshop.Roles.grant(second.name, "owner", true) == {:error, :one_owner_index}

    Mix.Tasks.Workshop.Grant.run([second.name, "--role", "owner", "--write"])
    assert_received {:mix_shell, :info, [line]}
    assert line == Workshop.Release.one_owner_sentence()
    assert line =~ "This Workshop allows one owner at most"
    assert line =~ "Workshop.Migration.allow_several_owners()"
    assert role_of(second.id) == "member"
    assert role_of(first.id) == "owner"

    # The owner again, and a member: unchanged rules.
    assert {:ok, _} = Workshop.Roles.grant(first.name, "owner", true)
    assert {:ok, _} = Workshop.Roles.grant(second.name, "member", true)

    # A race past the check (two grants at once): the index's refusal is
    # the same answer, never a raw unique violation.
    assert Workshop.Store.set_role(second.id, "owner") == {:error, :one_owner_index}
  end

  test "mint, list and revoke a builder agent, dry runs first; the token once" do
    user = account("member")
    Mix.Tasks.Workshop.Agent.run(["mint", user.name])
    assert_received {:mix_shell, :info, ["dry run: would mint a builder agent" <> _]}
    assert Workshop.Store.agents() == []

    Mix.Tasks.Workshop.Agent.run(["mint", user.name, "--write"])
    assert_received {:mix_shell, :info, [minted]}
    assert [_, token] = Regex.run(~r/: (wsa_[A-Za-z0-9_-]{43})$/, minted)

    Mix.Tasks.Workshop.Agent.run(["list"])
    assert_received {:mix_shell, :info, [listed]}
    assert listed =~ "\"#{user.name}'s agent\" builder for #{user.name}: active"
    refute listed =~ token

    Mix.Tasks.Workshop.Agent.run(["revoke", user.name])
    assert_received {:mix_shell, :info, ["dry run: would revoke" <> _]}
    assert Workshop.Store.unrevoked_agent(user.id)
    Mix.Tasks.Workshop.Agent.run(["revoke", user.name, "--write"])
    assert_received {:mix_shell, :info, ["revoked agent " <> _]}
    refute Workshop.Store.unrevoked_agent(user.id)

    assert_raise Mix.Error, fn ->
      Mix.Tasks.Workshop.Agent.run(["mint", user.name, "--name", "x"])
    end

    assert_raise Mix.Error, fn -> Mix.Tasks.Workshop.Agent.run(["bogus"]) end
  end
end
