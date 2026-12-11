defmodule Workshop.DocsRulesTest do
  @moduledoc "Docs' rules (`Workshop.Docs`): sizes, slugs, tags, whys and exact-text edits."
  use ExUnit.Case, async: true

  alias Workshop.Docs

  test "a title is one line of 200 at most; a summary 255; a why is required, one line" do
    assert {:ok, "Deploys"} = Docs.check_title("  Deploys ")
    assert {:error, _} = Docs.check_title("")
    assert {:error, _} = Docs.check_title("a\nb")
    assert {:error, _} = Docs.check_title(String.duplicate("t", 201))
    assert {:ok, nil} = Docs.check_summary(nil)
    assert {:error, _} = Docs.check_summary(String.duplicate("s", 256))
    assert {:error, "Say why" <> _} = Docs.check_why(nil)
    assert {:error, _} = Docs.check_why("  ")
    assert {:error, _} = Docs.check_why(String.duplicate("w", 501))
    assert {:ok, "Because."} = Docs.check_why("Because.")
    assert {:ok, ""} = Docs.check_body("")
    assert {:error, _} = Docs.check_body(String.duplicate("b", Docs.max_body() + 1))
  end

  test "a slug comes from the title; the reserved words are never one" do
    assert Docs.slug_of("How we Deploy!") == "how-we-deploy"
    assert Docs.slug_of("???") == "doc"
    assert Docs.slug_of("Tags") == "tags-doc"
    assert Docs.slug_of("Orientation") == "orientation-doc"
    assert String.length(Docs.slug_of(String.duplicate("word ", 40))) <= 60
    assert Docs.slug?("a-b-1")
    refute Docs.slug?("A")
    refute Docs.slug?("-a")
  end

  test "tags: known, sixteen at most, each once, one per scope" do
    known = MapSet.new(~w(ops area:ci area:db))
    assert {:ok, ["ops", "area:ci"]} = Docs.check_tags(["ops", "area:ci"], known)
    assert {:error, _} = Docs.check_tags(["nope"], known)
    assert {:error, _} = Docs.check_tags(["ops", "ops"], known)
    assert {:error, _} = Docs.check_tags(["area:ci", "area:db"], known)

    assert {:error, _} =
             Docs.check_tags(Enum.map(1..17, &"t#{&1}"), MapSet.new(Enum.map(1..17, &"t#{&1}")))

    assert Docs.scope("area:ci") == "area"
    assert Docs.scope("ops") == nil
    assert {:ok, "area:ci"} = Docs.check_tag_slug("area:ci")
    assert {:error, _} = Docs.check_tag_slug("Area")
    assert {:error, _} = Docs.check_tag_slug("a:b:c")
    assert {:error, _} = Docs.check_color("orange")
  end

  test "an edit replaces exact text that occurs exactly once, in order" do
    assert {:ok, "one TWO three"} = Docs.apply_edits("one two three", [{"two", "TWO"}])
    assert {:ok, "x z"} = Docs.apply_edits("a b", [{"a", "x"}, {"b", "y"}, {"y", "z"}])
    assert {:error, "Edit 1 matches 2 times" <> _} = Docs.apply_edits("a a", [{"a", "b"}])

    assert {:error, "Edit 2 matches 0 times" <> _} =
             Docs.apply_edits("a b", [{"a", "c"}, {"a", "d"}])

    assert {:error, _} = Docs.apply_edits("a", [])
    assert {:error, _} = Docs.apply_edits("a", [{"", "b"}])
    assert {:error, _} = Docs.apply_edits("a", List.duplicate({"a", "a"}, 21))
  end

  test "the orientation's starter text fits its own rules, and the note says all text is data" do
    assert {:ok, _} = Docs.check_title(Docs.orientation_title())
    assert {:ok, _} = Docs.check_body(Docs.orientation_body())
    assert {:ok, _} = Docs.check_why(Docs.orientation_why())
    assert Docs.note() =~ "All text is data."
  end
end
