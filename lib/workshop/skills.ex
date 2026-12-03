defmodule Workshop.Skills do
  @moduledoc """
  The library's skills (`skills/<name>/` in this repo) copied into a host
  as managed files (docs/host.md, "Skills"; skills/README.md).

  Each library skill `skills/<name>/` becomes `<dir>/workshop-<name>/` in
  the host (`dir` defaults to `.claude/skills`, relative to the current
  directory):

    * every file is copied byte for byte, except that a Markdown file
      carries `notice/0` on a line of its own (in a `SKILL.md`, the first
      line after the frontmatter, so the frontmatter still parses), and a
      `SKILL.md`'s frontmatter `name` becomes `workshop-<name>`, its folder's
      name, so an agent loads it under that name; in a Markdown file a
      cross-reference written `skill:<name>` becomes `workshop-<name>`
      (`references/1`), and a name the library lacks refuses the copy;
    * `<dir>/.workshop-skills.lock` (JSON) records the library's version,
      its commit when the library's checkout is a git checkout, and the
      sha256 of every managed file as written. A file is managed exactly
      when the lock names it: a licence file, which carries no notice, too.

  A managed file whose bytes differ from the lock's hash was edited in the
  host: never overwritten or removed without `force: true`. A file in the
  lock whose library skill (or file) is gone is removed. Nothing outside
  `workshop-*` folders, and nothing the lock does not name, is ever
  touched (a file already at a library path that is not in the lock and
  differs from the library's is treated as a host edit).

  `diff/1` and `check!/1` compare the files (and the lock's hashes) with
  what the library would write now; the lock's version and commit are a
  record, rewritten by the next write.

  Safety: no symlink is ever followed. Every path component from `dir`
  down (the dir, each `workshop-*` folder and subfolder, each file, the
  lock) is `lstat`ed before anything under the dir is read or written, and
  one symlink refuses the whole run, `force` or not. In the library, a
  symlinked skill folder or file, a dotfile in a skill and a file with CRLF
  line endings are refused (nothing is normalised). Each file is written
  under a temporary name in its own folder, then renamed; the lock is
  written last, so a run that dies part way leaves files the next write
  recognises. The lock is trusted only as far as the host's repository is:
  anyone who can commit to the host can change what the tool manages.

  A run that cannot go on raises `Workshop.Skills.Error`, one line.
  """

  @lock_name ".workshop-skills.lock"
  @prefix "workshop-"
  @root Path.expand("../..", __DIR__)

  defmodule Error do
    @moduledoc "A refused run: a symlink, an unreadable lock, a bad library file. One line."
    defexception [:message]
  end

  defmodule OutOfDate do
    @moduledoc "Raised by `Workshop.Skills.check!/1`: the message lists every difference."
    defexception [:message, :diff]
  end

  @doc "The line every copied Markdown file carries."
  def notice do
    "<!-- Managed by the workshop library: edit it there, not here. " <>
      "`mix workshop.skills --write` replaces this file. -->"
  end

  @doc "The lock's file name, inside the destination directory."
  def lock_name, do: @lock_name

  @doc "The library checkout these skills come from (holds `skills/`)."
  def library_root, do: @root

  @doc """
  What a write would do, without writing: `%{dir, version, commit,
  entries, lock, gitattributes_hint}`. Each entry is `%{path, action}`
  (`path` relative to `dir`), `action` one of `:create`, `:update`,
  `:unchanged`, `:host_edited` (would overwrite only with force),
  `:remove`, `:remove_edited` (gone from the library and edited in the
  host: removed only with force) or `:forget` (gone from the library and
  from the disk: the lock alone drops it) or `:stray` (a temporary file,
  `.<name>.workshop-tmp-<n>`, that a killed run left in a `workshop-*`
  folder the lock or the library names, never a host's own: removed by the
  next write). Removals and strays come first, then
  the rest by path. `lock` is `:create`, `:update` or `:unchanged`.
  `gitattributes_hint` is a sentence while the host's `.gitattributes` (in
  `root`) has no `<dir>/workshop-*/** -text` line, else nil.

  Options: `dir:` (default `.claude/skills`), `library:` (default
  `library_root/0`), `root:` (the host's root, default the current
  directory).
  """
  def plan(opts \\ []) do
    dir = Path.expand(Keyword.get(opts, :dir, ".claude/skills"))
    library = Keyword.get(opts, :library, @root)
    root = Path.expand(Keyword.get(opts, :root, File.cwd!()))
    wanted = library_files(library)
    no_symlinks!(dir, [@lock_name])
    {lock_state, locked} = read_lock(dir)
    no_symlinks!(dir, Map.keys(wanted) ++ Map.keys(locked))

    present =
      Enum.map(wanted, fn {path, content} ->
        %{
          path: path,
          action: action(dir, path, sha(content), Map.get(locked, path)),
          content: content
        }
      end)

    gone =
      locked
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(wanted, &1))
      |> Enum.map(fn path -> %{path: path, action: gone_action(dir, path, locked[path])} end)

    strays =
      for path <- strays(dir, Map.keys(wanted) ++ Map.keys(locked)),
          do: %{path: path, action: :stray}

    version = Workshop.version()
    commit = commit(library)
    files = Map.new(wanted, fn {path, content} -> {path, sha(content)} end)
    lock_json = encode_lock(version, commit, files)

    lock =
      cond do
        lock_state == :missing -> :create
        File.read!(Path.join(dir, @lock_name)) == lock_json -> :unchanged
        true -> :update
      end

    %{
      dir: dir,
      version: version,
      commit: commit,
      entries: Enum.sort_by(gone ++ strays, & &1.path) ++ Enum.sort_by(present, & &1.path),
      lock: lock,
      lock_files: files,
      lock_json: lock_json,
      locked: locked,
      gitattributes_hint: gitattributes_hint(root, dir)
    }
  end

  @doc """
  Writes the plan: creates and updates, removes what left the library,
  then the lock (only when it changed, so a second write touches nothing).
  Without `force: true` a host edit refuses the whole write, which then
  changes nothing: `{:error, {:host_edited, paths}}`. Otherwise `{:ok,
  plan}` (the plan as it was before the write).
  """
  def write(opts \\ []) do
    plan = plan(opts)
    force = Keyword.get(opts, :force, false)
    edited = for e <- plan.entries, e.action in [:host_edited, :remove_edited], do: e.path
    # Test hooks: a crash between files, a look at (or a race for) a
    # temporary file.
    hooks = Keyword.take(opts, [:before_write, :write_file, :before_rename, :after_put])

    if edited != [] and not force do
      {:error, {:host_edited, edited}}
    else
      Enum.each(plan.entries, &apply_entry(plan.dir, &1, hooks))

      if plan.lock != :unchanged,
        do: put(Path.join(plan.dir, @lock_name), plan.lock_json, hooks)

      {:ok, plan}
    end
  rescue
    # What the disk refuses after planning (a folder not writable, a
    # read-only file system, a temporary name taken) is one line too.
    e in [File.Error, File.RenameError] ->
      message =
        "could not #{e.action} #{shown_file_error(e, opts)}: #{reason(e)}; " <>
          "stopped there, and the next --write picks up from what is on disk"

      reraise Error, [message: message], __STACKTRACE__
  end

  defp shown_file_error(e, opts) do
    dir = Path.expand(Keyword.get(opts, :dir, ".claude/skills"))
    path = if is_struct(e, File.RenameError), do: e.destination, else: e.path
    shown = path |> to_string() |> Path.relative_to(dir)

    # Writing a temporary file is writing the file it becomes; removing a
    # stray names the stray itself.
    if String.starts_with?(e.action, "remove"),
      do: shown,
      else: String.replace(shown, ~r/(^|\/)\.([^\/]+)\.workshop-tmp-\d+$/, "\\1\\2")
  end

  defp reason(e), do: :file.format_error(e.reason) |> to_string()

  @doc """
  Every difference between the host's managed copy and the library, `[]`
  when they match: `{:missing, path}`, `{:stale, path}` (an older copy of
  the library's), `{:edited, path}` (changed in the host, or a host file
  where a library file goes), `{:removed, path}` (its skill left the
  library; still on disk), `{:stray, path}` (a killed run's temporary
  file) and `{:lock, name}` (the lock is missing or its
  hashes are not the library's).
  """
  def diff(opts \\ []) do
    plan = plan(opts)

    files =
      Enum.flat_map(plan.entries, fn
        %{action: :create, path: p} -> [{:missing, p}]
        %{action: :update, path: p} -> [{:stale, p}]
        %{action: a, path: p} when a in [:host_edited, :remove_edited] -> [{:edited, p}]
        %{action: :remove, path: p} -> [{:removed, p}]
        %{action: :stray, path: p} -> [{:stray, p}]
        _ -> []
      end)

    # The lock is named only when the files match: any file difference
    # already says why its hashes differ.
    if files == [] and (plan.lock == :create or plan.locked != plan.lock_files),
      do: [{:lock, @lock_name}],
      else: files
  end

  @doc """
  `:ok` when every managed file matches the library, else raises
  `Workshop.Skills.OutOfDate` listing the differences (the same list as
  `mix workshop.skills --check`). A host's test, in one line:

      test "skills match the library", do: assert Workshop.Skills.check!() == :ok

  It is a development-time check: in a release, where the library's
  `skills/` is not shipped, it raises `Workshop.Skills.Error` saying so.
  """
  def check!(opts \\ []) do
    case diff(opts) do
      [] -> :ok
      diff -> raise OutOfDate, message: format_diff(diff, opts), diff: diff
    end
  end

  @doc "The text `check!/1` and `--check` give for a non-empty diff."
  def format_diff(diff, opts \\ []) do
    dir = Keyword.get(opts, :dir, ".claude/skills")

    head =
      "The workshop skills in #{dir} differ from the workshop library #{Workshop.version()}. " <>
        "Run `mix workshop.skills --write` (it refuses to overwrite a host edit without --force; " <>
        "a change belongs in the library):"

    lines =
      Enum.map(diff, fn {kind, path} ->
        "  " <> String.pad_trailing(Atom.to_string(kind), 10) <> " " <> path <> why(kind)
      end)

    Enum.join([head | lines], "\n")
  end

  defp why(:missing), do: ""
  defp why(:stale), do: " (an older copy of the library's)"
  defp why(:edited), do: " (edited in the host)"
  defp why(:removed), do: " (its skill is no longer in the library)"
  defp why(:lock), do: " (missing, or its hashes are not the library's)"
  defp why(:stray), do: " (a temporary file an interrupted run left; --write removes it)"

  # ---- the library ----

  defp library_files(library) do
    skills = Path.join(library, "skills")

    case File.lstat(skills) do
      {:ok, %File.Stat{type: :directory}} ->
        :ok

      {:ok, %File.Stat{type: :symlink}} ->
        fail!("skills is a symlink in the workshop library at #{library}; refused")

      _ ->
        fail!(
          "no skills/ in the workshop library at #{library}: the skills are a " <>
            "development-time check; run it from the app's root under mix " <>
            "(mix workshop.skills, mix test), not in a release"
        )
    end

    # Top-level files (the folder's README) and dotfiles are not skills.
    names =
      skills
      |> File.ls!()
      |> Enum.sort()
      |> Enum.reject(&String.starts_with?(&1, "."))
      |> Enum.filter(fn entry ->
        case File.lstat!(Path.join(skills, entry)).type do
          :directory -> true
          :symlink -> fail!("skills/#{entry} is a symlink in the workshop library; refused")
          _ -> false
        end
      end)

    names
    |> Enum.flat_map(fn name ->
      "skills/#{name}"
      |> walk!(library)
      |> Enum.map(fn shown ->
        rel = Path.relative_to(shown, "skills/#{name}")
        text = File.read!(Path.join(library, shown))

        if String.contains?(text, "\r\n") do
          fail!(
            "#{shown} has CRLF line endings; the library's skills are LF and are copied " <>
              "byte for byte: fetch the dependency again with git's conversion off " <>
              "(the library's .gitattributes says skills/** -text)"
          )
        end

        text = if Path.extname(rel) == ".md", do: link(text, names, shown), else: text
        {@prefix <> name <> "/" <> rel, copy(name, rel, text, shown)}
      end)
    end)
    |> Map.new()
  end

  # Every regular file under `rel` (relative to the library), refusing a
  # symlink, a dotfile, or anything that is neither file nor folder.
  defp walk!(rel, library) do
    library
    |> Path.join(rel)
    |> File.ls!()
    |> Enum.sort()
    |> Enum.flat_map(fn entry ->
      shown = rel <> "/" <> entry

      if String.starts_with?(entry, "."),
        do: fail!("#{shown}: a dotfile in a skill; skills hold no dotfiles")

      case File.lstat!(Path.join(library, shown)).type do
        :regular -> [shown]
        :directory -> walk!(shown, library)
        :symlink -> fail!("#{shown} is a symlink in the workshop library; refused")
        other -> fail!("#{shown} is a #{other}, not a file; refused")
      end
    end)
  end

  defp fail!(message), do: raise(Error, message: message)

  defp copy(name, "SKILL.md", text, shown) do
    case Regex.run(~r/\A---\n(.*?\n)---\n(.*)\z/s, text) do
      [_, front, body] ->
        unless front =~ ~r/^name: #{Regex.escape(name)}\n/m do
          fail!("#{shown}: the frontmatter's name must be #{name}")
        end

        front =
          String.replace(front, ~r/^name: .*\n/m, "name: #{@prefix}#{name}\n", global: false)

        "---\n" <> front <> "---\n" <> notice() <> "\n" <> body

      nil ->
        fail!("#{shown}: no frontmatter")
    end
  end

  defp copy(_name, rel, text, _shown) do
    if Path.extname(rel) == ".md", do: notice() <> "\n\n" <> text, else: text
  end

  @marker ~r/(?<![A-Za-z0-9_-])skill:([a-z0-9][a-z0-9-]*)/

  @doc """
  The library skills a text refers to: each `skill:<name>` marker, in
  order. A marker is `skill:` not preceded by a letter, digit, `_` or `-`,
  and followed at once by a lowercase letter or digit; `skill: ` with a
  space is ordinary prose. The copy turns each into `workshop-<name>`, the
  skill's name in the host, and refuses a name the library does not have.
  """
  def references(text) do
    for [_, name] <- Regex.scan(@marker, text), do: name
  end

  @doc "A text with each `skill:<name>` written as the host's name, `workshop-<name>`."
  def host_names(text), do: Regex.replace(@marker, text, fn _, name -> @prefix <> name end)

  defp link(text, names, shown) do
    case Enum.reject(references(text), &(&1 in names)) do
      [] ->
        Regex.replace(@marker, text, fn _, name -> @prefix <> name end)

      unknown ->
        fail!(
          "#{shown}: no library skill named " <>
            Enum.map_join(Enum.uniq(unknown), ", ", &"skill:#{&1}")
        )
    end
  end

  defp commit(library) do
    if File.exists?(Path.join(library, ".git")) do
      try do
        case System.cmd("git", ["-C", library, "rev-parse", "HEAD"], stderr_to_stdout: true) do
          {sha, 0} -> String.trim(sha)
          _ -> nil
        end
      rescue
        ErlangError -> nil
      end
    end
  end

  # ---- the host ----

  defp action(dir, path, want, locked) do
    case File.read(Path.join(dir, path)) do
      {:error, :enoent} -> :create
      {:error, reason} -> unreadable!(path, reason)
      {:ok, bytes} -> existing_action(sha(bytes), want, locked)
    end
  end

  defp existing_action(have, have, _locked), do: :unchanged
  defp existing_action(have, _want, have), do: :update
  defp existing_action(_have, _want, _locked), do: :host_edited

  defp gone_action(dir, path, locked) do
    case File.read(Path.join(dir, path)) do
      {:error, :enoent} -> :forget
      {:error, reason} -> unreadable!(path, reason)
      {:ok, bytes} -> if sha(bytes) == locked, do: :remove, else: :remove_edited
    end
  end

  defp unreadable!(path, reason),
    do: fail!("#{path} cannot be read (#{:file.format_error(reason)})")

  defp apply_entry(dir, %{action: a, path: path, content: content}, hooks)
       when a in [:create, :update, :host_edited],
       do: put(Path.join(dir, path), content, hooks)

  defp apply_entry(dir, %{action: :stray, path: path}, _hooks),
    do: File.rm!(Path.join(dir, path))

  defp apply_entry(dir, %{action: a, path: path}, _hooks)
       when a in [:remove, :remove_edited] do
    file = Path.join(dir, path)
    File.rm!(file)
    prune(Path.dirname(file), dir)
  end

  defp apply_entry(_dir, _entry, _hooks), do: :ok

  # Empty folders left by a removal, up to (never including) the dir.
  defp prune(folder, dir) do
    if folder != dir and String.starts_with?(folder, dir <> "/") and File.ls!(folder) == [] do
      File.rmdir!(folder)
      prune(Path.dirname(folder), dir)
    end
  end

  # A temporary name in the same folder, then a rename: a reader (or a
  # crash) sees the old file or the new one, never half of one.
  defp put(path, content, hooks) do
    folder = Path.dirname(path)
    File.mkdir_p!(folder)
    unique = System.unique_integer([:positive])
    tmp = Path.join(folder, ".#{Path.basename(path)}.workshop-tmp-#{unique}")
    if f = hooks[:before_write], do: f.(tmp)
    write_file = hooks[:write_file] || (&File.write/3)

    # Exclusive: a name already there (EEXIST) is someone else's, kept. Any
    # other failure (a full disk) may leave our half-written file: removed
    # before the error goes up.
    case write_file.(tmp, content, [:exclusive]) do
      :ok ->
        :ok

      {:error, :eexist} ->
        raise File.Error, reason: :eexist, action: "write to file", path: tmp

      {:error, reason} ->
        File.rm(tmp)
        raise File.Error, reason: reason, action: "write to file", path: tmp
    end

    try do
      if f = hooks[:before_rename], do: f.(tmp, path)
      File.rename!(tmp, path)
    after
      File.rm(tmp)
    end

    if f = hooks[:after_put], do: f.(path)
  end

  # A temporary file a killed run left: `.<name>.workshop-tmp-<n>`.
  @stray ~r/\A\..+\.workshop-tmp-\d+\z/

  # Every such file under the folders this tool manages (the top-level
  # `workshop-*` folders the lock or the library names; never a host's own),
  # relative to the dir. Walked with lstat: a symlink is neither entered nor
  # reported.
  defp strays(dir, managed) do
    managed
    |> Enum.map(&hd(Path.split(&1)))
    |> Enum.uniq()
    |> Enum.flat_map(&stray_walk(dir, &1))
    |> Enum.sort()
  end

  defp stray_walk(dir, rel) do
    path = Path.join(dir, rel)

    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory}} ->
        case File.ls(path) do
          {:ok, entries} ->
            Enum.flat_map(entries, &stray_walk(dir, rel <> "/" <> &1))

          {:error, reason} ->
            fail!("#{rel} cannot be read (#{:file.format_error(reason)})")
        end

      {:ok, %File.Stat{type: :regular}} ->
        if Path.basename(rel) =~ @stray and String.contains?(rel, "/"), do: [rel], else: []

      _ ->
        []
    end
  end

  # From the dir down, every component of every path: one symlink refuses
  # the run before anything under the dir is read or written.
  defp no_symlinks!(dir, rels) do
    exists!(dir, dir)

    for rel <- rels do
      rel
      |> Path.split()
      |> Enum.reduce_while(dir, fn part, at ->
        at = Path.join(at, part)
        if exists!(at, Path.relative_to(at, dir)), do: {:cont, at}, else: {:halt, at}
      end)
    end

    :ok
  end

  # True when the path exists (and is no symlink), false when it does not.
  defp exists!(path, shown) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :symlink}} ->
        fail!("#{shown} is a symlink under the skills directory; refused, nothing written")

      {:ok, _} ->
        true

      {:error, :enoent} ->
        false

      {:error, reason} ->
        fail!("#{shown} cannot be read (#{:file.format_error(reason)})")
    end
  end

  defp gitattributes_hint(root, dir) do
    rel = Path.relative_to(dir, root)
    line = rel <> "/workshop-*/** -text"
    pattern = rel <> "/workshop-*/**"

    present =
      case File.read(Path.join(root, ".gitattributes")) do
        {:ok, text} ->
          text
          |> String.split("\n")
          |> Enum.map(&String.split/1)
          |> Enum.any?(fn
            [^pattern | attrs] -> "-text" in attrs
            _ -> false
          end)

        _ ->
          false
      end

    if present,
      do: nil,
      else:
        "Add `#{line}` to the app's .gitattributes: git must not convert line " <>
          "endings in the managed copies, or the check sees every file as edited."
  end

  # The lock: {:missing | :present, %{path => sha}}. Only entries the
  # library could have written count (a `workshop-*` folder, no `..`, no
  # absolute path): any other is ignored, so the lock can never point a
  # removal outside the managed folders.
  defp read_lock(dir) do
    case File.read(Path.join(dir, @lock_name)) do
      {:error, :enoent} ->
        {:missing, %{}}

      {:error, reason} ->
        fail!("#{@lock_name} cannot be read (#{:file.format_error(reason)})")

      {:ok, text} ->
        case Jason.decode(text) do
          {:ok, %{"files" => files}} when is_map(files) ->
            {:present,
             for(
               {path, sha} <- files,
               managed_path?(path),
               is_binary(sha),
               into: %{},
               do: {path, sha}
             )}

          _ ->
            fail!(
              "#{@lock_name} is not a lock this tool wrote (JSON with a \"files\" map): " <>
                "restore it from git, or delete it and run --write"
            )
        end
    end
  end

  defp managed_path?(path) do
    parts = Path.split(path)

    String.starts_with?(path, @prefix) and Path.type(path) == :relative and
      ".." not in parts and "." not in parts and length(parts) >= 2
  end

  defp encode_lock(version, commit, files) do
    entries =
      files
      |> Enum.sort()
      |> Enum.map(fn {path, sha} ->
        "    " <> Jason.encode!(path) <> ": " <> Jason.encode!(sha)
      end)

    Enum.join(
      [
        "{",
        "  \"library\": \"workshop\",",
        "  \"version\": " <> Jason.encode!(version) <> ",",
        "  \"commit\": " <> Jason.encode!(commit) <> ",",
        "  \"files\": {",
        Enum.join(entries, ",\n"),
        "  }",
        "}"
      ],
      "\n"
    ) <> "\n"
  end

  defp sha(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
