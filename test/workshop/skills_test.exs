defmodule Workshop.SkillsTest do
  @moduledoc """
  `mix workshop.skills` and `Workshop.Skills` (docs/host.md, "Skills"): a
  library skill `skills/<name>/` is copied into the host at
  `<dir>/workshop-<name>/`, each Markdown file with the managed notice, and
  `<dir>/.workshop-skills.lock` records the library's version and commit and
  each managed file's sha256. A dry run unless --write; --check fails on a
  missing, stale or host-edited managed file; a host edit is refused
  without --force; a skill gone from the library is removed; nothing else
  in the directory is touched.

  Every test here runs against a small library of its own in a temporary
  directory, never the repo's `skills/` (that is
  `Workshop.SkillsLibraryTest`).
  """
  use ExUnit.Case, async: false

  alias Workshop.Skills

  @moduletag :tmp_dir

  @alpha_skill """
  ---
  name: alpha
  description: Use when testing the copy. Not for anything else.
  ---

  # Alpha

  Read `notes.md` in this folder.
  """

  @beta_skill """
  ---
  name: beta
  description: Use when testing removal.
  ---

  # Beta
  """

  setup %{tmp_dir: tmp} do
    library = Path.join(tmp, "library")
    host = Path.join(tmp, "host")
    File.mkdir_p!(host)

    put(library, "skills/alpha/SKILL.md", @alpha_skill)
    put(library, "skills/alpha/notes.md", "# Notes\n\nA reference file.\n")
    put(library, "skills/alpha/VENDOR.md", "# Vendor\n\nWritten here.\n")
    put(library, "skills/alpha/LICENSE-upstream.txt", "MIT License\n\nverbatim\n")
    put(library, "skills/beta/SKILL.md", @beta_skill)
    put(library, "skills/beta/VENDOR.md", "# Vendor\n")
    put(library, "skills/README.md", "# Skills\n")

    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)

    dir = Path.join(host, ".claude/skills")
    {:ok, library: library, host: host, dir: dir, opts: [library: library, dir: dir]}
  end

  defp put(root, rel, content) do
    path = Path.join(root, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp task(args, ctx), do: Mix.Tasks.Workshop.Skills.run(args ++ ["--dir", ctx.dir], ctx.library)

  defp lock(dir), do: dir |> Path.join(".workshop-skills.lock") |> File.read!() |> Jason.decode!()

  defp sha(path), do: :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)

  defp tree(dir) do
    if File.dir?(dir) do
      Path.wildcard(Path.join(dir, "**"), match_dot: true)
      |> Enum.filter(&File.regular?/1)
      |> Map.new(&{Path.relative_to(&1, dir), File.read!(&1)})
    else
      %{}
    end
  end

  defp infos do
    Stream.repeatedly(fn ->
      receive do
        {:mix_shell, _, [line]} -> line
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(& &1)
  end

  @managed ~w(workshop-alpha/LICENSE-upstream.txt workshop-alpha/SKILL.md
              workshop-alpha/VENDOR.md workshop-alpha/notes.md
              workshop-beta/SKILL.md workshop-beta/VENDOR.md)

  test "a dry run writes nothing and lists every file it would create", ctx do
    task([], ctx)
    assert tree(ctx.host) == %{}
    [head | lines] = infos()
    assert head =~ "dry run"
    assert head =~ "--write"
    for path <- @managed, do: assert("create     #{path}" in lines)
    assert "lock       create .workshop-skills.lock" in lines
  end

  test "--write copies each skill under workshop-<name> with the notice and writes the lock",
       ctx do
    task(["--write"], ctx)
    files = tree(ctx.dir)
    assert Enum.sort(Map.keys(files)) == Enum.sort([".workshop-skills.lock" | @managed])

    skill = files["workshop-alpha/SKILL.md"]

    assert skill ==
             "---\nname: workshop-alpha\n" <>
               "description: Use when testing the copy. Not for anything else.\n---\n" <>
               Skills.notice() <>
               "\n\n# Alpha\n\nRead `notes.md` in this folder.\n"

    assert files["workshop-alpha/notes.md"] ==
             Skills.notice() <> "\n\n# Notes\n\nA reference file.\n"

    assert files["workshop-alpha/VENDOR.md"] ==
             Skills.notice() <> "\n\n# Vendor\n\nWritten here.\n"

    # A licence is carried verbatim: the lock alone marks it managed.
    assert files["workshop-alpha/LICENSE-upstream.txt"] == "MIT License\n\nverbatim\n"
    # The library's own README is not a skill.
    refute Enum.any?(Map.keys(files), &String.contains?(&1, "README"))

    lock = lock(ctx.dir)
    assert lock["library"] == "workshop"
    assert lock["version"] == Workshop.version()
    # A library checkout without git history has no commit to record.
    assert lock["commit"] == nil

    assert lock["files"] ==
             Map.new(@managed, fn path -> {path, sha(Path.join(ctx.dir, path))} end)

    assert Skills.diff(ctx.opts) == []
    assert Skills.check!(ctx.opts) == :ok
    assert task(["--check"], ctx) == :ok
  end

  test "the library's commit is recorded when its checkout has one", ctx do
    {_, 0} = System.cmd("git", ["init", "-q", ctx.library])

    {_, 0} =
      System.cmd("git", [
        "-C",
        ctx.library,
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.invalid",
        "commit",
        "-q",
        "--allow-empty",
        "-m",
        "x"
      ])

    {head, 0} = System.cmd("git", ["-C", ctx.library, "rev-parse", "HEAD"])
    task(["--write"], ctx)
    assert lock(ctx.dir)["commit"] == String.trim(head)
  end

  test "a second --write changes nothing", ctx do
    task(["--write"], ctx)
    before = tree(ctx.dir)
    stats = Map.new(Map.keys(before), &{&1, File.stat!(Path.join(ctx.dir, &1)).mtime})
    _ = infos()

    Process.sleep(1100)
    task(["--write"], ctx)
    assert tree(ctx.dir) == before
    assert Map.new(Map.keys(before), &{&1, File.stat!(Path.join(ctx.dir, &1)).mtime}) == stats

    lines = infos()
    for path <- @managed, do: assert("unchanged  #{path}" in lines)
    assert "lock       unchanged .workshop-skills.lock" in lines
  end

  test "each copied SKILL.md's frontmatter parses and names its folder", ctx do
    task(["--write"], ctx)

    for folder <- ["workshop-alpha", "workshop-beta"] do
      text = File.read!(Path.join([ctx.dir, folder, "SKILL.md"]))
      fields = Workshop.SkillsLibraryTest.frontmatter!(text)
      assert fields["name"] == folder
      assert fields["description"] =~ "Use when"
    end
  end

  test "a host edit is detected, and --write refuses it without --force", ctx do
    task(["--write"], ctx)
    edited = Path.join(ctx.dir, "workshop-alpha/notes.md")
    File.write!(edited, "# Notes\n\nThe host changed this.\n")

    assert Skills.diff(ctx.opts) == [{:edited, "workshop-alpha/notes.md"}]
    error = assert_raise Workshop.Skills.OutOfDate, fn -> Skills.check!(ctx.opts) end
    assert error.message =~ "edited     workshop-alpha/notes.md"

    assert_raise Mix.Error, ~r/edited     workshop-alpha\/notes\.md/, fn ->
      task(["--check"], ctx)
    end

    # The dry run names it; --write refuses and writes nothing at all.
    _ = infos()
    task([], ctx)
    assert "host-edited workshop-alpha/notes.md (--force overwrites it)" in infos()

    put(ctx.library, "skills/beta/VENDOR.md", "# Vendor\n\nNewer.\n")
    before = tree(ctx.dir)

    assert_raise Mix.Error, ~r/workshop-alpha\/notes\.md.*--force/s, fn ->
      task(["--write"], ctx)
    end

    assert tree(ctx.dir) == before

    task(["--write", "--force"], ctx)
    assert File.read!(edited) == Skills.notice() <> "\n\n# Notes\n\nA reference file.\n"
    assert File.read!(Path.join(ctx.dir, "workshop-beta/VENDOR.md")) =~ "Newer."
    assert Skills.check!(ctx.opts) == :ok
  end

  test "a file the host deleted is missing; --write puts it back", ctx do
    task(["--write"], ctx)
    File.rm!(Path.join(ctx.dir, "workshop-beta/SKILL.md"))
    assert Skills.diff(ctx.opts) == [{:missing, "workshop-beta/SKILL.md"}]
    task(["--write"], ctx)
    assert Skills.diff(ctx.opts) == []
  end

  test "a stale copy after the library's skill changes is detected and updated", ctx do
    task(["--write"], ctx)
    put(ctx.library, "skills/alpha/SKILL.md", @alpha_skill <> "\nA new line.\n")

    assert Skills.diff(ctx.opts) == [{:stale, "workshop-alpha/SKILL.md"}]

    assert_raise Mix.Error, ~r/stale      workshop-alpha\/SKILL\.md/, fn ->
      task(["--check"], ctx)
    end

    _ = infos()
    task([], ctx)
    assert "update     workshop-alpha/SKILL.md" in infos()

    task(["--write"], ctx)
    assert File.read!(Path.join(ctx.dir, "workshop-alpha/SKILL.md")) =~ "A new line."

    assert lock(ctx.dir)["files"]["workshop-alpha/SKILL.md"] ==
             sha(Path.join(ctx.dir, "workshop-alpha/SKILL.md"))

    assert Skills.check!(ctx.opts) == :ok
  end

  test "a file added to a library skill is missing until written", ctx do
    task(["--write"], ctx)
    put(ctx.library, "skills/beta/more.md", "# More\n")
    assert Skills.diff(ctx.opts) == [{:missing, "workshop-beta/more.md"}]
  end

  test "a skill removed from the library is removed, listed first in the dry run", ctx do
    task(["--write"], ctx)
    File.rm_rf!(Path.join(ctx.library, "skills/beta"))

    assert Skills.diff(ctx.opts) == [
             {:removed, "workshop-beta/SKILL.md"},
             {:removed, "workshop-beta/VENDOR.md"}
           ]

    _ = infos()
    task([], ctx)
    [_head, first, second | _] = infos()
    assert first == "remove     workshop-beta/SKILL.md"
    assert second == "remove     workshop-beta/VENDOR.md"

    task(["--write"], ctx)
    refute File.exists?(Path.join(ctx.dir, "workshop-beta"))
    refute Map.has_key?(lock(ctx.dir)["files"], "workshop-beta/SKILL.md")
    assert Skills.check!(ctx.opts) == :ok
  end

  test "a removed skill the host edited is refused without --force", ctx do
    task(["--write"], ctx)
    File.write!(Path.join(ctx.dir, "workshop-beta/SKILL.md"), "mine now\n")
    File.rm_rf!(Path.join(ctx.library, "skills/beta"))

    assert {:edited, "workshop-beta/SKILL.md"} in Skills.diff(ctx.opts)
    assert_raise Mix.Error, ~r/workshop-beta\/SKILL\.md/, fn -> task(["--write"], ctx) end
    assert File.read!(Path.join(ctx.dir, "workshop-beta/SKILL.md")) == "mine now\n"

    task(["--write", "--force"], ctx)
    refute File.exists?(Path.join(ctx.dir, "workshop-beta"))
  end

  test "the host's own skills, and anything outside the lock, are never touched", ctx do
    own = %{
      "deploying/SKILL.md" => "---\nname: deploying\ndescription: Host's own.\n---\n",
      "workshop-ours/SKILL.md" =>
        "---\nname: workshop-ours\ndescription: Not the library's.\n---\n",
      "workshop-alpha/scratch.md" => "the host's own note in a managed folder\n",
      "README.md" => "host readme\n"
    }

    for {rel, content} <- own, do: put(ctx.dir, rel, content)

    task(["--write"], ctx)
    File.rm_rf!(Path.join(ctx.library, "skills/alpha"))
    task(["--write"], ctx)

    files = tree(ctx.dir)
    for {rel, content} <- own, do: assert(files[rel] == content)
    refute Map.has_key?(files, "workshop-alpha/SKILL.md")
    assert Skills.diff(ctx.opts) == []
  end

  test "a lock entry outside workshop-* is ignored, never removed", ctx do
    task(["--write"], ctx)
    put(ctx.dir, "deploying/SKILL.md", "host\n")
    path = Path.join(ctx.dir, ".workshop-skills.lock")
    lock = lock(ctx.dir)

    File.write!(
      path,
      Jason.encode!(
        Map.put(
          lock,
          "files",
          Map.merge(lock["files"], %{
            "deploying/SKILL.md" => sha(Path.join(ctx.dir, "deploying/SKILL.md")),
            "workshop-x/../deploying/SKILL.md" => "0"
          })
        )
      )
    )

    task(["--write"], ctx)
    assert File.read!(Path.join(ctx.dir, "deploying/SKILL.md")) == "host\n"
    refute Map.has_key?(lock(ctx.dir)["files"], "deploying/SKILL.md")
  end

  test "an existing file not in the lock that differs is the host's: refused without --force",
       ctx do
    put(ctx.dir, "workshop-beta/SKILL.md", "a host's own workshop-beta\n")
    assert {:edited, "workshop-beta/SKILL.md"} in Skills.diff(ctx.opts)
    assert_raise Mix.Error, fn -> task(["--write"], ctx) end

    assert File.read!(Path.join(ctx.dir, "workshop-beta/SKILL.md")) ==
             "a host's own workshop-beta\n"
  end

  test "a missing lock with matching files is only the lock", ctx do
    task(["--write"], ctx)
    File.rm!(Path.join(ctx.dir, ".workshop-skills.lock"))
    assert Skills.diff(ctx.opts) == [{:lock, ".workshop-skills.lock"}]
    task(["--write"], ctx)
    assert Skills.diff(ctx.opts) == []
  end

  test "a lock left by an older library version is rewritten; --check compares the files",
       ctx do
    task(["--write"], ctx)
    path = Path.join(ctx.dir, ".workshop-skills.lock")
    File.write!(path, Jason.encode!(Map.put(lock(ctx.dir), "version", "0.0.1")))
    assert Skills.diff(ctx.opts) == []
    _ = infos()
    task(["--write"], ctx)
    assert "lock       update .workshop-skills.lock" in infos()
    assert lock(ctx.dir)["version"] == Workshop.version()
  end

  test "usage errors" do
    assert_raise Mix.Error, ~r/Usage/, fn ->
      Mix.Tasks.Workshop.Skills.run(["--write", "--check"])
    end

    assert_raise Mix.Error, ~r/Usage/, fn -> Mix.Tasks.Workshop.Skills.run(["extra"]) end
    assert_raise Mix.Error, ~r/Usage/, fn -> Mix.Tasks.Workshop.Skills.run(["--bogus"]) end
  end

  test "a library SKILL.md whose name is not its folder is refused", ctx do
    put(ctx.library, "skills/beta/SKILL.md", String.replace(@beta_skill, "name: beta", "name: b"))
    assert_raise ArgumentError, ~r/skills\/beta\/SKILL\.md/, fn -> Skills.diff(ctx.opts) end
  end

  test "a skill:<name> cross-reference becomes the host's name, wherever it is in Markdown",
       ctx do
    put(ctx.library, "skills/alpha/SKILL.md", """
    ---
    name: alpha
    description: Use when testing links (see skill:beta). Not for anything else.
    ---

    # Alpha

    The skill:beta skill has the rest; skill:alpha is this one.
    Prose with a colon, as in this skill: never a marker; nor my-skill:beta.
    """)

    put(ctx.library, "skills/alpha/notes.md", "Read skill:beta.\n")

    task(["--write"], ctx)
    skill = File.read!(Path.join(ctx.dir, "workshop-alpha/SKILL.md"))

    assert Workshop.SkillsLibraryTest.frontmatter!(skill)["description"] ==
             "Use when testing links (see workshop-beta). Not for anything else."

    assert skill =~ "The workshop-beta skill has the rest; workshop-alpha is this one.\n"
    assert skill =~ "as in this skill: never a marker; nor my-skill:beta.\n"
    refute skill =~ "skill:beta skill"

    assert File.read!(Path.join(ctx.dir, "workshop-alpha/notes.md")) ==
             Skills.notice() <> "\n\nRead workshop-beta.\n"

    # A licence is never rewritten.
    put(ctx.library, "skills/alpha/LICENSE-upstream.txt", "skill:nobody\n")
    task(["--write"], ctx)

    assert File.read!(Path.join(ctx.dir, "workshop-alpha/LICENSE-upstream.txt")) ==
             "skill:nobody\n"

    assert task(["--check"], ctx) == :ok
    assert Skills.check!(ctx.opts) == :ok
  end

  test "a skill:<name> the library does not have refuses the copy, writing nothing", ctx do
    put(ctx.library, "skills/beta/VENDOR.md", "See skill:gamma.\n")

    assert_raise ArgumentError,
                 ~r/skills\/beta\/VENDOR\.md: no library skill named skill:gamma/,
                 fn ->
                   task(["--write"], ctx)
                 end

    assert tree(ctx.host) == %{}

    put(ctx.library, "skills/beta/VENDOR.md", "See skill:beta-.\n")
    assert_raise ArgumentError, ~r/skill:beta-/, fn -> Skills.diff(ctx.opts) end
  end

  test "references/1 finds only markers" do
    assert Skills.references("skill:a, (skill:b-c) x-skill:d skill: e skill:F skill:g9") ==
             ["a", "b-c", "g9"]
  end
end
