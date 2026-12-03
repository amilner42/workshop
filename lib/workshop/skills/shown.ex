defmodule Workshop.Skills.Shown do
  @moduledoc """
  The library's skills as people read them in the Workshop (docs/workshop.md,
  "Skills"): read from `skills/<name>/` when the library compiles, so a
  deployed host serves them with no file access. Each is its host name
  (`workshop-<name>`, as agents load it), its frontmatter `description`,
  its `SKILL.md` body (the frontmatter left out, `skill:<name>` written as
  the host's name), its reference files and its sources (`VENDOR.md` and
  any licence file). Read only: what agents load is the host's copy.
  """

  @root Path.expand("../../..", __DIR__)
  @pattern Path.join(@root, "skills/*/*")

  @paths @pattern |> Path.wildcard() |> Enum.filter(&File.regular?/1) |> Enum.sort()
  for path <- @paths, do: @external_resource(path)
  @paths_hash :erlang.md5(Enum.join(@paths, "\n"))

  @doc false
  def __mix_recompile__? do
    paths = @pattern |> Path.wildcard() |> Enum.filter(&File.regular?/1) |> Enum.sort()
    :erlang.md5(Enum.join(paths, "\n")) != @paths_hash
  end

  @prefix "workshop-"

  parse = fn dir, files ->
    read = fn file -> File.read!(Path.join(dir, file)) end

    {front, body} =
      case String.split(read.("SKILL.md"), "\n---\n", parts: 2) do
        ["---\n" <> front, body] -> {front, body}
        _ -> raise "#{dir}/SKILL.md: no frontmatter"
      end

    field = fn key ->
      Enum.find_value(String.split(front, "\n"), fn line ->
        case String.split(line, ": ", parts: 2) do
          [^key, value] -> String.trim(value)
          _ -> nil
        end
      end)
    end

    named = fn text -> Workshop.Skills.host_names(text) end
    rest = files -- ["SKILL.md"]
    sources = Enum.filter(rest, &(&1 == "VENDOR.md" or String.starts_with?(&1, "LICENSE")))

    %{
      name: @prefix <> Path.basename(dir),
      description: named.(field.("description") || ""),
      body: named.(String.trim_leading(body, "\n")),
      references: for(f <- rest -- sources, do: %{file: f, text: named.(read.(f))}),
      sources:
        for(f <- Enum.sort_by(sources, &(&1 != "VENDOR.md")), do: %{file: f, text: read.(f)})
    }
  end

  @skills @paths
          |> Enum.group_by(&Path.dirname/1, &Path.basename/1)
          |> Enum.filter(fn {_dir, files} -> "SKILL.md" in files end)
          |> Enum.map(fn {dir, files} -> parse.(dir, Enum.sort(files)) end)
          |> Enum.sort_by(& &1.name)

  @doc "Every skill: `%{name, description, body, references, sources}`, by name."
  def all, do: @skills

  @doc "How many there are."
  def count, do: length(@skills)

  @doc "One skill by its host name (`workshop-<name>`), or nil."
  def get(name) when is_binary(name), do: Enum.find(@skills, &(&1.name == name))
  def get(_), do: nil
end
