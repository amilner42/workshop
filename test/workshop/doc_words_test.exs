defmodule Workshop.DocWordsTest do
  @moduledoc """
  Docs replaced the knowledge base (docs/workshop.md, "Docs"): no string
  the page draws, no sentence the server answers and no line the CLI
  prints says "fact" or "truth". What remains are names, not words: the
  legacy message kinds `truth` and `dispute` (drawn as quiet lines by their
  stored words), the old tables a later release drops, the migrations
  that made them, and the column a thread kept.
  """
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)

  # Names, not words: the legacy kinds, the tables and columns, classes.
  @internal [
    ~r/^(truth|dispute)$/,
    ~r/^ws-[a-z-]+$/,
    ~r/workshop_truth|truth_id|SELECT|INSERT|UPDATE|DELETE|JOIN|WHERE/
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
    |> Enum.filter(&(&1 =~ ~r/\b(truths?|facts?)\b/i))
    |> Enum.reject(fn s -> Enum.any?(@internal, &(s =~ &1)) end)
  end

  test "the page draws no word fact or truth" do
    found =
      for f <- Path.wildcard(Path.join(@root, "elm/src/Workshop/*.elm")),
          s <- said(strings(File.read!(f), "--")),
          do: {Path.basename(f), s}

    assert found == []
  end

  test "the server says no word fact or truth to a person or an agent" do
    found =
      for f <-
            Path.wildcard(Path.join(@root, "lib/**/*.ex"))
            |> Enum.reject(&(&1 =~ ~r{/migrations?/|/migration\.ex$|/migration/})),
          s <- said(strings(File.read!(f), "#")),
          do: {Path.relative_to(f, @root), s}

    assert found == []
  end

  test "the CLI prints no word fact or truth, and its old commands are gone" do
    cli = File.read!(Path.join(@root, "bin/workshop"))
    printed = cli |> String.split("\n") |> Enum.filter(&(&1 =~ ~r/\b(die|echo|printf)\b/))
    assert Enum.filter(printed, &(&1 =~ ~r/\b(truths?|facts?)\b/i)) == []
    refute cli =~ ~r/^\s+(brief|fact\|truth|facts\|truths)\)/m
    refute cli =~ "--cite"
  end
end
