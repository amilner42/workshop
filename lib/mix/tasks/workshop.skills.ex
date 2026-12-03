defmodule Mix.Tasks.Workshop.Skills do
  @shortdoc "Copy the library's skills into .claude/skills (dry run unless --write)"
  @moduledoc """
  Copies each of the library's skills (`skills/<name>/`) into the host as
  managed files at `.claude/skills/workshop-<name>/`, with the lock
  `.claude/skills/.workshop-skills.lock` (docs/host.md, "Skills";
  `Workshop.Skills`).

      mix workshop.skills                 # dry run: what --write would do
      mix workshop.skills --write         # copy, update, remove; write the lock
      mix workshop.skills --write --force # also overwrite (or remove) host edits
      mix workshop.skills --check         # exit 1 with the list unless all match
      mix workshop.skills --dir PATH      # another destination (default .claude/skills)

  Each line names a file and what happens to it: `remove` (its skill left
  the library; listed first), `create`, `update`, `unchanged`,
  `host-edited` (changed in the host: `--write` refuses, writing nothing,
  unless `--force`), `forget` (gone from both: the lock drops it), `stray`
  (a temporary file a killed run left in a folder this tool manages:
  removed), then the lock. It manages only the `workshop-*` folders the
  lock or the library names, and in them only the files the lock names
  and its own temporary names; a host's own folders and files, a
  `workshop-*` one included, are never read past their names nor touched.
  A change to a skill belongs in the library.
  """
  use Mix.Task

  alias Workshop.Skills

  @usage "Usage: mix workshop.skills [--write [--force] | --check] [--dir PATH]"

  @impl true
  def run(args), do: run(args, Skills.library_root())

  @doc false
  def run(args, library) do
    case OptionParser.parse(args,
           strict: [write: :boolean, check: :boolean, force: :boolean, dir: :string]
         ) do
      {opts, [], []} ->
        if opts[:write] && opts[:check], do: Mix.raise(@usage)
        dir = Keyword.get(opts, :dir, ".claude/skills")
        skill_opts = [dir: dir, library: library, force: Keyword.get(opts, :force, false)]

        try do
          cond do
            opts[:check] -> check(skill_opts)
            opts[:write] -> write(skill_opts)
            true -> dry_run(skill_opts)
          end
        rescue
          e in Skills.Error -> Mix.raise(e.message)
        end

      _ ->
        Mix.raise(@usage)
    end
  end

  defp check(opts) do
    case Skills.diff(opts) do
      [] ->
        say(
          "The workshop skills in #{opts[:dir]} match the workshop library #{Workshop.version()}."
        )

      diff ->
        Mix.raise(Skills.format_diff(diff, opts))
    end
  end

  defp dry_run(opts) do
    plan = Skills.plan(opts)
    say("dry run: #{head(plan, opts)}; --write does it")
    report(plan, opts[:force])
  end

  defp write(opts) do
    case Skills.write(opts) do
      {:ok, plan} ->
        say("wrote #{head(plan, opts)}")
        report(plan, opts[:force])
        if plan.gitattributes_hint, do: say(plan.gitattributes_hint)

      {:error, {:host_edited, paths}} ->
        Mix.raise(
          "Refused, nothing written: edited in the host:\n" <>
            Enum.map_join(paths, "\n", &("  " <> &1)) <>
            "\nA change belongs in the library; --force overwrites (or removes) them."
        )
    end
  end

  defp head(plan, opts) do
    commit = if plan.commit, do: "commit #{plan.commit}", else: "no commit known"
    "#{opts[:dir]} from the workshop library #{plan.version} (#{commit})"
  end

  defp report(plan, force) do
    Enum.each(plan.entries, fn %{action: action, path: path} ->
      say(line(label(action), path <> suffix(action, force)))
    end)

    say(line("lock", "#{plan.lock} #{Skills.lock_name()}"))
  end

  defp line(label, rest), do: String.pad_trailing(label, 10) <> " " <> rest

  defp label(:host_edited), do: "host-edited"
  defp label(:remove_edited), do: "host-edited"
  defp label(action), do: Atom.to_string(action)

  defp suffix(:host_edited, true), do: " (overwritten: --force)"
  defp suffix(:host_edited, _), do: " (--force overwrites it)"
  defp suffix(:remove_edited, true), do: " (its skill left the library; removed: --force)"
  defp suffix(:remove_edited, _), do: " (its skill left the library; --force removes it)"
  defp suffix(:forget, _), do: " (already gone; the lock drops it)"
  defp suffix(:stray, _), do: " (left by an interrupted run; --write removes it)"
  defp suffix(_, _), do: ""

  defp say(line), do: Mix.shell().info(line)
end
