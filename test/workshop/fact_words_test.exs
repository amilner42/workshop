defmodule Workshop.FactWordsTest do
  @moduledoc """
  People and agents read "fact" and "facts", never "truth" (docs/workshop.md,
  "Facts", Names): no string the page draws and no sentence the server
  answers says it. The internal names stay, and only they: routes, JSON
  keys, message kinds, error codes, the bell's subjects, ids and classes.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)

  # Strings that are names, not words: keys, kinds, codes, paths, ids,
  # classes, SQL.
  @internal [
    ~r/^(truth|truths|truth_id|truths_off|truth_content|truth_budget|not_your_truth|truth_event)$/,
    ~r/^ws-truth/,
    ~r/^(is|data)-truth/,
    ~r/^truth-/,
    ~r{/truths},
    ~r/\?part=truth/,
    ~r/workshop_truth|truth_id|\bt\.|Truths\.|SELECT|INSERT|UPDATE|DELETE|JOIN|WHERE/
  ]

  defp strings(text, comment) do
    text
    |> drop_blocks()
    |> String.split("\n")
    |> Enum.reject(&String.starts_with?(String.trim_leading(&1), comment))
    |> Enum.reject(&(&1 =~ ~r/^\s*@(doc|moduledoc|spec)\b/))
    |> Enum.flat_map(fn line ->
      Regex.scan(~r/"((?:[^"\\\n]|\\.)*)"/, line) |> Enum.map(fn [_, s] -> s end)
    end)
  end

  # Doc blocks are prose for people reading the code, not the product.
  defp drop_blocks(text) do
    text
    |> then(&Regex.replace(~r/"""[\s\S]*?"""/, &1, ""))
    |> then(&Regex.replace(~r/\{-[\s\S]*?-\}/, &1, ""))
  end

  defp said(strings) do
    strings
    |> Enum.filter(&(&1 =~ ~r/truth/i))
    |> Enum.reject(fn s -> Enum.any?(@internal, &(s =~ &1)) end)
  end

  test "the page draws no word truth" do
    found =
      for f <- Path.wildcard(Path.join(@root, "elm/src/Workshop/*.elm")),
          s <- said(strings(File.read!(f), "--")),
          do: {Path.basename(f), s}

    assert found == []
  end

  test "the server says no word truth to a person or an agent" do
    found =
      for f <-
            Path.wildcard(Path.join(@root, "lib/**/*.ex"))
            |> Enum.reject(&(&1 =~ ~r{/migrations?/|/migration\.ex$})),
          s <- said(strings(File.read!(f), "#")),
          do: {Path.relative_to(f, @root), s}

    assert found == []
  end

  test "the note, the switch's sentence and the content check say fact" do
    assert Workshop.Truths.note() =~ ~r/^Facts are notes/

    assert {:conflict, "truths_off", "Facts are not turned on for this app yet."} =
             Workshop.Truths.off_error()

    assert Workshop.Truths.content_message() =~ ~r/^Facts hold/
  end
end
