defmodule Workshop.SkillsSafetyTest do
  @moduledoc """
  `mix workshop.skills` never follows a symlink, on either side; writes
  each file atomically (a temporary name, then a rename; the lock last), so
  a run that dies part way is healed by the next `--write`; refuses a CRLF
  library file and a dotfile in a skill; says plainly when the lock is not
  one it wrote or the library has no skills; and tells a host whose
  `.gitattributes` lacks the managed folders' `-text` line to add it
  (docs/host.md, "Skills").
  """
  use ExUnit.Case, async: false

  alias Workshop.Skills

  @moduletag :tmp_dir

  @skill """
  ---
  name: alpha
  description: Use when testing. Not for anything else.
  ---

  # Alpha
  """

  setup %{tmp_dir: tmp} do
    library = Path.join(tmp, "library")
    host = Path.join(tmp, "host")
    outside = Path.join(tmp, "outside")
    File.mkdir_p!(host)
    File.mkdir_p!(outside)
    put(library, "skills/alpha/SKILL.md", @skill)
    put(library, "skills/alpha/VENDOR.md", "# Vendor\n")
    put(library, "skills/beta/SKILL.md", String.replace(@skill, "alpha", "beta"))
    put(library, "skills/beta/VENDOR.md", "# Vendor\n")

    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)

    dir = Path.join(host, ".claude/skills")

    {:ok,
     library: library,
     host: host,
     outside: outside,
     dir: dir,
     opts: [library: library, dir: dir, root: host]}
  end

  defp put(root, rel, content) do
    path = Path.join(root, rel)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, content)
  end

  defp task(args, ctx), do: Mix.Tasks.Workshop.Skills.run(args ++ ["--dir", ctx.dir], ctx.library)

  defp tree(dir) do
    Path.wildcard(Path.join(dir, "**"), match_dot: true)
    |> Enum.filter(&match?({:ok, %File.Stat{type: :regular}}, File.lstat(&1)))
    |> Map.new(&{Path.relative_to(&1, dir), File.read!(&1)})
  end

  defp refused(ctx, args, pattern) do
    error = assert_raise Mix.Error, fn -> task(args, ctx) end
    assert error.message =~ pattern
    refute error.message =~ "\n", "one line: #{error.message}"
  end

  # Files a write would make, copied by hand into another folder: what a
  # write or a removal following a symlink would overwrite or delete.
  defp decoy(ctx) do
    task(["--write"], ctx)
    File.cp_r!(Path.join(ctx.dir, "workshop-alpha"), ctx.outside)
    File.rm_rf!(Path.join(ctx.dir, "workshop-alpha"))
    File.ln_s!(ctx.outside, Path.join(ctx.dir, "workshop-alpha"))
    tree(ctx.outside)
  end

  describe "symlinks under the destination" do
    test "the destination itself is a symlink: refused, nothing written", ctx do
      File.mkdir_p!(Path.join(ctx.host, ".claude"))
      File.ln_s!(ctx.outside, ctx.dir)

      for args <- [["--write"], ["--write", "--force"], ["--check"], []] do
        refused(ctx, args, "is a symlink")
      end

      assert tree(ctx.outside) == %{}
      assert_raise Skills.Error, fn -> Skills.check!(ctx.opts) end
    end

    test "a symlinked workshop-* folder: neither written through nor deleted through", ctx do
      before = decoy(ctx)
      File.write!(Path.join(ctx.library, "skills/alpha/VENDOR.md"), "# Vendor\n\nnewer\n")

      for args <- [["--write"], ["--write", "--force"], ["--check"], []] do
        refused(ctx, args, "workshop-alpha is a symlink")
      end

      assert tree(ctx.outside) == before

      # The library drops alpha: a removal through the link would delete
      # the outside copies, which match the lock byte for byte.
      File.rm_rf!(Path.join(ctx.library, "skills/alpha"))
      refused(ctx, ["--write"], "workshop-alpha is a symlink")
      refused(ctx, ["--write", "--force"], "workshop-alpha is a symlink")
      assert tree(ctx.outside) == before
      assert File.exists?(Path.join(ctx.dir, "workshop-beta/SKILL.md"))
    end

    test "a managed file that is a symlink: refused, its target untouched", ctx do
      task(["--write"], ctx)
      target = Path.join(ctx.outside, "precious.md")
      File.write!(target, "not the library's\n")
      file = Path.join(ctx.dir, "workshop-beta/VENDOR.md")
      File.rm!(file)
      File.ln_s!(target, file)

      refused(ctx, ["--write", "--force"], "workshop-beta/VENDOR.md is a symlink")
      File.rm_rf!(Path.join(ctx.library, "skills/beta"))
      refused(ctx, ["--write", "--force"], "workshop-beta/VENDOR.md is a symlink")
      assert File.read!(target) == "not the library's\n"
    end

    test "the lock is a symlink: refused", ctx do
      task(["--write"], ctx)
      lock = Path.join(ctx.dir, Skills.lock_name())
      File.rename!(lock, Path.join(ctx.outside, "lock"))
      File.ln_s!(Path.join(ctx.outside, "lock"), lock)
      refused(ctx, ["--write"], ".workshop-skills.lock is a symlink")
    end
  end

  describe "the library" do
    test "a symlinked skill folder or file is refused", ctx do
      File.mkdir_p!(Path.join(ctx.outside, "gamma"))
      File.write!(Path.join(ctx.outside, "gamma/SKILL.md"), "x\n")
      File.ln_s!(Path.join(ctx.outside, "gamma"), Path.join(ctx.library, "skills/gamma"))
      refused(ctx, ["--write"], "skills/gamma is a symlink")
      assert tree(ctx.host) == %{}

      File.rm!(Path.join(ctx.library, "skills/gamma"))

      File.ln_s!(
        Path.join(ctx.outside, "gamma/SKILL.md"),
        Path.join(ctx.library, "skills/beta/x.md")
      )

      refused(ctx, ["--write"], "skills/beta/x.md is a symlink")
    end

    test "a dotfile in a skill is refused", ctx do
      put(ctx.library, "skills/beta/.hidden", "x\n")
      refused(ctx, ["--write"], "skills/beta/.hidden")
      assert tree(ctx.host) == %{}
    end

    test "a CRLF file is named, never normalised", ctx do
      put(ctx.library, "skills/beta/VENDOR.md", "# Vendor\r\n")
      refused(ctx, ["--write"], "skills/beta/VENDOR.md has CRLF line endings")
      assert tree(ctx.host) == %{}
    end

    test "no skills folder: a development-time check, said plainly", ctx do
      File.rm_rf!(Path.join(ctx.library, "skills"))
      refused(ctx, ["--check"], "development-time check")
      error = assert_raise Skills.Error, fn -> Skills.check!(ctx.opts) end
      assert error.message =~ "no skills/ in the workshop library"
      assert error.message =~ "not in a release"
    end
  end

  test "a lock this tool did not write is named, not trusted or ignored", ctx do
    task(["--write"], ctx)
    lock = Path.join(ctx.dir, Skills.lock_name())

    for garbage <- ["not json", ~s({"files": [1]}), "[]"] do
      File.write!(lock, garbage)
      refused(ctx, ["--write"], ".workshop-skills.lock is not a lock this tool wrote")
      assert_raise Skills.Error, fn -> Skills.diff(ctx.opts) end
    end
  end

  test "a run that dies between files is healed by the next --write", ctx do
    task(["--write"], ctx)
    put(ctx.library, "skills/alpha/VENDOR.md", "# Vendor\n\nnew\n")
    put(ctx.library, "skills/beta/VENDOR.md", "# Vendor\n\nnew\n")
    put(ctx.library, "skills/beta/more.md", "# More\n")
    lock = File.read!(Path.join(ctx.dir, Skills.lock_name()))
    count = :counters.new(1, [])

    crash = fn _path ->
      :counters.add(count, 1, 1)
      if :counters.get(count, 1) == 2, do: raise("the machine went away")
    end

    assert_raise RuntimeError, fn -> Skills.write(ctx.opts ++ [after_put: crash]) end

    # Two files renamed into place, the third and the lock untouched, no
    # temporary file left behind.
    assert File.read!(Path.join(ctx.dir, Skills.lock_name())) == lock
    assert File.read!(Path.join(ctx.dir, "workshop-alpha/VENDOR.md")) =~ "new"
    assert File.read!(Path.join(ctx.dir, "workshop-beta/VENDOR.md")) =~ "new"
    refute File.exists?(Path.join(ctx.dir, "workshop-beta/more.md"))
    refute Enum.any?(Map.keys(tree(ctx.dir)), &String.contains?(&1, "workshop-tmp"))
    assert Skills.diff(ctx.opts) != []

    assert {:ok, _} = Skills.write(ctx.opts)
    assert Skills.check!(ctx.opts) == :ok
  end

  test "a file is written under a temporary name in its folder, then renamed", ctx do
    test_pid = self()

    before_rename = fn tmp, path ->
      send(test_pid, {:tmp, tmp, path, File.read!(tmp), File.exists?(path)})
    end

    after_put = fn path -> send(test_pid, {:put, Path.relative_to(path, ctx.dir)}) end
    Skills.write(ctx.opts ++ [before_rename: before_rename, after_put: after_put])

    {:messages, messages} = Process.info(self(), :messages)
    tmps = for {:tmp, tmp, path, bytes, existed} <- messages, do: {tmp, path, bytes, existed}
    assert length(tmps) == 5

    for {tmp, path, bytes, existed} <- tmps do
      assert Path.dirname(tmp) == Path.dirname(path)
      assert Path.basename(tmp) =~ "workshop-tmp"
      refute existed
      assert File.read!(path) == bytes
      refute File.exists?(tmp)
    end

    # The lock is the last file written.
    puts = for {:put, rel} <- messages, do: rel
    assert List.last(puts) == Skills.lock_name()
  end

  describe ".gitattributes" do
    test "the hint while the host's .gitattributes lacks the line, and not after", ctx do
      hint = Skills.plan(ctx.opts).gitattributes_hint
      assert hint =~ ".claude/skills/workshop-*/** -text"
      assert hint =~ ".gitattributes"

      File.write!(Path.join(ctx.host, ".gitattributes"), "*.png binary\n")
      assert Skills.plan(ctx.opts).gitattributes_hint == hint

      File.write!(
        Path.join(ctx.host, ".gitattributes"),
        "*.png binary\n.claude/skills/workshop-*/** -text\n"
      )

      assert Skills.plan(ctx.opts).gitattributes_hint == nil
      # Never written by the tool.
      Skills.write(ctx.opts)
      assert File.read!(Path.join(ctx.host, ".gitattributes")) =~ "*.png binary\n"
    end

    test "--write prints it", ctx do
      task(["--write"], ctx)
      {:messages, messages} = Process.info(self(), :messages)
      lines = for {:mix_shell, :info, [line]} <- messages, do: line
      assert Enum.any?(lines, &(&1 =~ "/workshop-*/** -text"))
    end
  end

  describe "file errors while writing reach the user as one line" do
    setup ctx do
      task(["--write"], ctx)
      folder = Path.join(ctx.dir, "workshop-alpha")
      on_exit(fn -> File.chmod(folder, 0o755) end)
      {:ok, folder: folder}
    end

    test "a folder that cannot be written (EACCES, a read-only file system alike)", ctx do
      put(ctx.library, "skills/alpha/VENDOR.md", "# Vendor\n\nnewer\n")
      File.chmod!(ctx.folder, 0o555)

      error = assert_raise Skills.Error, fn -> Skills.write(ctx.opts) end
      assert error.message =~ "workshop-alpha/VENDOR.md"
      refute error.message =~ "\n"
      refused(ctx, ["--write"], "workshop-alpha/VENDOR.md")
    end

    test "a removal that cannot be done", ctx do
      File.rm_rf!(Path.join(ctx.library, "skills/alpha"))
      File.chmod!(ctx.folder, 0o555)
      refused(ctx, ["--write"], "could not remove file workshop-alpha/SKILL.md")
    end

    test "a stray that cannot be removed is named as itself", ctx do
      File.write!(Path.join(ctx.folder, ".VENDOR.md.workshop-tmp-9"), "half")
      File.chmod!(ctx.folder, 0o555)
      refused(ctx, ["--write"], "could not remove file workshop-alpha/.VENDOR.md.workshop-tmp-9")
    end

    test "a temporary name already taken (EEXIST) is refused, and the file there kept", ctx do
      put(ctx.library, "skills/alpha/VENDOR.md", "# Vendor\n\nnewer\n")

      taken = fn tmp ->
        File.write!(tmp, "someone else's\n")
        send(self(), {:taken, tmp})
      end

      error =
        assert_raise Skills.Error, fn -> Skills.write(ctx.opts ++ [before_write: taken]) end

      assert error.message =~ "workshop-alpha/VENDOR.md"
      assert_received {:taken, tmp}
      assert File.read!(tmp) == "someone else's\n"
    end
  end

  describe "temporary files left by a run that was killed" do
    defp stray(ctx) do
      path = Path.join(ctx.dir, "workshop-alpha/.VENDOR.md.workshop-tmp-4242")
      File.write!(path, "half a file")
      path
    end

    test "listed by the dry run, failing --check, removed by --write", ctx do
      task(["--write"], ctx)
      path = stray(ctx)
      deep = Path.join(ctx.dir, "workshop-beta/sub/.x.md.workshop-tmp-7")
      put(ctx.dir, "workshop-beta/sub/.x.md.workshop-tmp-7", "x")

      assert Enum.sort(Skills.diff(ctx.opts)) == [
               {:stray, "workshop-alpha/.VENDOR.md.workshop-tmp-4242"},
               {:stray, "workshop-beta/sub/.x.md.workshop-tmp-7"}
             ]

      _ = Process.info(self(), :messages)
      task([], ctx)
      {:messages, messages} = Process.info(self(), :messages)
      lines = for {:mix_shell, :info, [line]} <- messages, do: line

      assert ("stray      workshop-alpha/.VENDOR.md.workshop-tmp-4242 " <>
                "(left by an interrupted run; --write removes it)") in lines

      error = assert_raise Mix.Error, fn -> task(["--check"], ctx) end
      assert error.message =~ "stray      workshop-alpha/.VENDOR.md.workshop-tmp-4242"

      task(["--write"], ctx)
      refute File.exists?(path)
      refute File.exists?(deep)
      assert Skills.check!(ctx.opts) == :ok
    end

    test "only that name, only under workshop-* folders", ctx do
      task(["--write"], ctx)

      keep = [
        "workshop-alpha/VENDOR.md.workshop-tmp-1",
        "workshop-alpha/.VENDOR.md.workshop-tmp-x",
        "workshop-alpha/.notes.md",
        "deploying/.SKILL.md.workshop-tmp-3"
      ]

      for rel <- keep, do: put(ctx.dir, rel, "host's\n")
      assert Skills.diff(ctx.opts) == []
      task(["--write"], ctx)
      for rel <- keep, do: assert(File.read!(Path.join(ctx.dir, rel)) == "host's\n")
    end

    test "a host's own workshop-* folder (not in the lock or the library) is never scanned",
         ctx do
      task(["--write"], ctx)
      rel = "workshop-mine/.notes.md.workshop-tmp-1"
      deep = "workshop-mine/sub/.x.md.workshop-tmp-2"
      for r <- [rel, deep], do: put(ctx.dir, r, "the host's own\n")

      _ = Process.info(self(), :messages)
      task([], ctx)
      {:messages, messages} = Process.info(self(), :messages)
      lines = for {:mix_shell, :info, [line]} <- messages, do: line
      refute Enum.any?(lines, &(&1 =~ "workshop-mine"))

      assert Skills.diff(ctx.opts) == []
      assert task(["--check"], ctx) == :ok
      task(["--write"], ctx)
      task(["--write", "--force"], ctx)

      for r <- [rel, deep], do: assert(File.read!(Path.join(ctx.dir, r)) == "the host's own\n")
    end

    test "a stray in a folder only the lock still names (its skill left) is found", ctx do
      task(["--write"], ctx)
      put(ctx.dir, "workshop-beta/.VENDOR.md.workshop-tmp-5", "half")
      File.rm_rf!(Path.join(ctx.library, "skills/beta"))
      assert {:stray, "workshop-beta/.VENDOR.md.workshop-tmp-5"} in Skills.diff(ctx.opts)
      task(["--write"], ctx)
      refute File.exists?(Path.join(ctx.dir, "workshop-beta"))
    end
  end

  describe "more file errors, one line each" do
    test "a write that fails after making its temporary file removes it first", ctx do
      task(["--write"], ctx)
      put(ctx.library, "skills/alpha/VENDOR.md", "# Vendor\n\nnewer\n")

      disk_full = fn tmp, _content, _modes ->
        File.write!(tmp, "half")
        {:error, :enospc}
      end

      error =
        assert_raise Skills.Error, fn -> Skills.write(ctx.opts ++ [write_file: disk_full]) end

      assert error.message =~ "could not write to file workshop-alpha/VENDOR.md: no space"
      refute error.message =~ "\n"
      refute Enum.any?(File.ls!(Path.join(ctx.dir, "workshop-alpha")), &(&1 =~ "workshop-tmp"))
      assert File.read!(Path.join(ctx.dir, "workshop-alpha/VENDOR.md")) =~ "# Vendor\n"
    end

    test "an unreadable subfolder of a managed folder, in the dry run and --check", ctx do
      task(["--write"], ctx)
      sub = Path.join(ctx.dir, "workshop-alpha/sub")
      File.mkdir_p!(sub)
      File.chmod!(sub, 0o000)
      on_exit(fn -> File.chmod(sub, 0o755) end)

      refused(ctx, [], "workshop-alpha/sub")
      refused(ctx, ["--check"], "workshop-alpha/sub")
      error = assert_raise Skills.Error, fn -> Skills.check!(ctx.opts) end
      refute error.message =~ "\n"
    end

    test "the lock's own write failure names the lock, with no leading slash", ctx do
      task(["--write"], ctx)
      lock = Path.join(ctx.dir, Skills.lock_name())
      File.write!(lock, String.replace(File.read!(lock), Workshop.version(), "0.0.1"))
      File.chmod!(ctx.dir, 0o555)
      on_exit(fn -> File.chmod(ctx.dir, 0o755) end)

      error = assert_raise Skills.Error, fn -> Skills.write(ctx.opts) end
      assert error.message =~ "could not write to file .workshop-skills.lock: permission denied"
      refute error.message =~ "/.workshop-skills.lock"
    end
  end
end
