defmodule Workshop.Web.SkillsPageTest do
  @moduledoc """
  The library's skills for people, read only (docs/workshop.md, "Skills"):
  compiled from `skills/` as it is on disk; a role-holder's two doors; for
  a guest or an account with no role the unknown answer; nothing for
  agents, of either kind.
  """
  use Workshop.ConnCase, async: false

  import Workshop.TruthFixtures

  alias Workshop.Skills.Shown

  @skills Path.expand("../../../skills", __DIR__)

  defp on_disk do
    for dir <- File.ls!(@skills),
        File.regular?(Path.join([@skills, dir, "SKILL.md"])),
        into: %{} do
      {"workshop-" <> dir, File.ls!(Path.join(@skills, dir)) |> Enum.sort()}
    end
  end

  test "the compiled list matches the files on disk" do
    disk = on_disk()
    assert Enum.map(Shown.all(), & &1.name) == disk |> Map.keys() |> Enum.sort()
    assert Shown.count() == map_size(disk)

    for s <- Shown.all() do
      dir = Path.join(@skills, String.replace_prefix(s.name, "workshop-", ""))
      raw = File.read!(Path.join(dir, "SKILL.md"))
      [_, described] = Regex.run(~r/\ndescription: (.*)\n/, raw)
      assert s.description == Workshop.Skills.host_names(described), s.name
      assert Workshop.Skills.references(s.description) == [], s.name
      assert s.description =~ ~r/^Use /, s.name
      refute String.starts_with?(s.body, "---"), s.name
      assert Workshop.Skills.references(s.body) == [], s.name
      files = Map.fetch!(disk, s.name) -- ["SKILL.md"]
      assert Enum.sort(Enum.map(s.references ++ s.sources, & &1.file)) == files, s.name
      assert hd(s.sources).file == "VENDOR.md", s.name
      assert hd(s.sources).text == File.read!(Path.join(dir, "VENDOR.md")), s.name
    end

    # A skill:<name> marker is shown as the name agents load it by.
    loop = Shown.get("workshop-the-loop")
    assert loop.body =~ "workshop-mocks-first"
    assert Shown.get("the-loop") == nil
  end

  test "a role-holder reads the list and one skill; an unknown name is not there" do
    for role <- ["owner", "member"] do
      who = account(role)
      list = person_get(who, "/skills") |> ok!()
      assert list["version"] == Workshop.version()
      assert length(list["skills"]) == Shown.count()

      assert %{"name" => "workshop-the-loop", "description" => "Use " <> _} =
               Enum.find(list["skills"], &(&1["name"] == "workshop-the-loop"))

      one = person_get(who, "/skills/workshop-shipping") |> ok!()
      assert one["version"] == Workshop.version()

      assert %{"name" => "workshop-shipping", "body" => body, "sources" => [vendor | _]} =
               one["skill"]

      assert body =~ "# "
      assert vendor["file"] == "VENDOR.md"

      assert {404, _} = person_get(who, "/skills/workshop-nothing") |> refused()
      assert {404, _} = person_get(who, "/skills/shipping") |> refused()
    end

    # The list's answer says how many there are, so the page draws its tab.
    assert person_get(account("owner"), "") |> ok!() |> Map.fetch!("skills") == Shown.count()
  end

  test "nobody else, and no agent of either kind, reads them" do
    plain = account(nil)
    assert {:unknown, 404} = unknown_answer(fn -> person_get(plain, "/skills") end)

    assert {:unknown, 404} =
             unknown_answer(fn -> person_get(plain, "/skills/workshop-shipping") end)

    member = account("member")
    Repo.query!("UPDATE users SET name = 'Bo' WHERE id = $1::text::uuid", [member.id])
    {:ok, %{token: builder}} = Workshop.Agents.mint("Bo", true)

    for token <- [token(), builder] do
      for path <- [
            "/papi/workshop/skills",
            "/papi/workshop/agent/skills",
            "/papi/workshop/agent/skills/workshop-shipping"
          ] do
        assert {:unknown, 404} =
                 unknown_answer(fn ->
                   Phoenix.ConnTest.dispatch(
                     agent(build_conn(), token),
                     @endpoint,
                     :get,
                     path,
                     nil
                   )
                 end),
               path
      end
    end
  end
end
