defmodule Workshop.VersionTest do
  @moduledoc """
  `Workshop.version/0` is the library's version in `mix.exs`, and
  CHANGELOG.md's newest entry is that version.
  """
  use ExUnit.Case, async: true

  test "Workshop.version/0 is mix.exs's version and the changelog's newest entry" do
    assert Workshop.version() == Mix.Project.config()[:version]

    changelog = File.read!(Path.expand("../../CHANGELOG.md", __DIR__))
    assert [_, newest] = Regex.run(~r/^## (\d+\.\d+\.\d+)$/m, changelog)
    assert newest == Workshop.version()
  end
end
