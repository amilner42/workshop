defmodule Workshop.SkillsLibraryTest do
  @moduledoc """
  The rules of the repo's `skills/` folder (skills/README.md), held for
  every skill there now and every one added later: a folder per skill with
  a `SKILL.md` whose frontmatter parses and names the folder, a narrow
  description ("Use ...", saying what it is not for), a `VENDOR.md`; Markdown and plain text only (no
  script, no hook); no URL in a SKILL.md or a reference file; a SKILL.md at
  most 185 lines. And the copy itself: every library skill copies cleanly,
  and the package ships the folder.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @skills Path.join(@root, "skills")

  @doc """
  The frontmatter of a SKILL.md as a map, raising unless it is the plain
  subset of YAML every skill here uses: `---`, then `key: value` lines (a
  plain scalar each, which no YAML parser reads otherwise), then `---`.
  """
  def frontmatter!(text) do
    [_, block] = Regex.run(~r/\A---\n(.*?)\n---\n/s, text) || raise "no frontmatter"

    block
    |> String.split("\n")
    |> Enum.reduce(%{}, fn line, acc ->
      [_, key, value] = Regex.run(~r/\A([a-z][a-z0-9_-]*): (.+)\z/, line) || raise line
      if Map.has_key?(acc, key), do: raise("duplicate key #{key}")
      plain_scalar!(value)
      Map.put(acc, key, value)
    end)
  end

  defp plain_scalar!(value) do
    if value =~ ~r/\A[-?:,\[\]{}#&*!|>'"%@`]/ or value =~ ~r/: | #|\s\z/ do
      raise "not a plain YAML scalar: #{value}"
    end
  end

  defp skill_names do
    @skills
    |> File.ls!()
    |> Enum.filter(&File.dir?(Path.join(@skills, &1)))
    |> Enum.sort()
  end

  defp files(name) do
    Path.wildcard(Path.join([@skills, name, "**"]), match_dot: true)
    |> Enum.filter(&File.regular?/1)
  end

  test "there are skills, and a README that lists each of them" do
    names = skill_names()
    assert names != []
    readme = File.read!(Path.join(@skills, "README.md"))
    for name <- names, do: assert(readme =~ "`#{name}`", "skills/README.md lists #{name}")
  end

  test "every skill: lowercase hyphenated name, SKILL.md and VENDOR.md" do
    for name <- skill_names() do
      assert name =~ ~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/, name
      refute String.starts_with?(name, "workshop-"), "the copy adds the prefix: #{name}"
      assert File.regular?(Path.join([@skills, name, "SKILL.md"])), "#{name}/SKILL.md"
      assert File.regular?(Path.join([@skills, name, "VENDOR.md"])), "#{name}/VENDOR.md"
    end
  end

  test "every SKILL.md: frontmatter parses, names its folder, says when to use it" do
    for name <- skill_names() do
      fields = frontmatter!(File.read!(Path.join([@skills, name, "SKILL.md"])))
      assert Map.keys(fields) |> Enum.sort() == ["description", "name"], name
      assert fields["name"] == name
      # Narrow: when to load it, and when not to.
      assert String.starts_with?(fields["description"], "Use "), name
      assert fields["description"] =~ ~r/\bnot for\b/i, "#{name}: say what it is not for"
      assert String.length(fields["description"]) <= 400, "#{name}: a narrow description"
    end
  end

  test "every SKILL.md is at most 185 lines" do
    for name <- skill_names() do
      text = File.read!(Path.join([@skills, name, "SKILL.md"]))
      count = text |> String.trim_trailing("\n") |> String.split("\n") |> length()
      assert count <= 185, "#{name}/SKILL.md has #{count} lines"
    end
  end

  test "no symlink and no dotfile anywhere under skills/" do
    all = Path.wildcard(Path.join(@skills, "**"), match_dot: true)

    for path <- [@skills | all] do
      rel = Path.relative_to(path, @root)
      {:ok, %File.Stat{type: type}} = File.lstat(path)
      assert type in [:regular, :directory], "#{rel} is a #{type}"
      refute String.starts_with?(Path.basename(path), "."), "#{rel}: no dotfiles in skills"
    end
  end

  test "LF only, and git never converts them (.gitattributes)" do
    for name <- skill_names(), path <- files(name) do
      refute File.read!(path) =~ "\r", "#{Path.relative_to(path, @root)} has a CR"
    end

    assert File.read!(Path.join(@root, ".gitattributes")) =~ ~r/^skills\/\*\* -text$/m
  end

  test "markdown and plain text only: no script, no hook, nothing executable" do
    for name <- skill_names(), path <- files(name) do
      rel = Path.relative_to(path, @root)
      assert Path.extname(path) in [".md", ".txt"], "#{rel}: only .md and .txt"
      %File.Stat{mode: mode} = File.stat!(path)
      assert Bitwise.band(mode, 0o111) == 0, "#{rel} is executable"
    end
  end

  test "no URL in any SKILL.md or reference file (VENDOR.md and licences may cite sources)" do
    for name <- skill_names(), path <- files(name), Path.extname(path) == ".md" do
      base = Path.basename(path)

      if base != "VENDOR.md" do
        text = File.read!(path)
        rel = Path.relative_to(path, @root)
        refute text =~ ~r{[a-z][a-z0-9+.-]*://}i, "#{rel} holds a URL"
        refute text =~ ~r{\bwww\.}i, "#{rel} holds a URL"
      end
    end
  end

  test "every skill:<name> cross-reference names a skill in the library" do
    names = skill_names()

    for name <- names, path <- files(name), Path.extname(path) == ".md" do
      for ref <- Workshop.Skills.references(File.read!(path)) do
        assert ref in names, "#{Path.relative_to(path, @root)}: skill:#{ref} is no library skill"
      end
    end
  end

  @tag :tmp_dir
  test "every library skill copies cleanly and checks clean", %{tmp_dir: tmp} do
    dir = Path.join(tmp, "skills")
    plan = Workshop.Skills.plan(dir: dir)
    assert Enum.all?(plan.entries, &(&1.action == :create))
    assert {:ok, _} = Workshop.Skills.write(dir: dir)
    assert Workshop.Skills.check!(dir: dir) == :ok

    for name <- skill_names() do
      copied = File.read!(Path.join([dir, "workshop-#{name}", "SKILL.md"]))
      assert frontmatter!(copied)["name"] == "workshop-#{name}"
      assert Workshop.Skills.references(copied) == [], "#{name}: a marker left in the copy"
    end
  end

  test "the package ships skills/" do
    assert "skills" in Mix.Project.config()[:package][:files]
  end
end
