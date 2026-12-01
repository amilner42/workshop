defmodule Workshop.MixTasksTest do
  @moduledoc "`mix workshop.grant` and `mix workshop.revoke`: a dry run unless --write."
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
end
