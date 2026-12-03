defmodule Workshop.PackageTest do
  @moduledoc """
  The hex package carries the library, never the dev-only gallery
  (docs/client.md, "The gallery"): `bin/gallery` and `elm/gallery` stay in
  the repository.
  """
  use ExUnit.Case, async: true

  test "the package names bin/workshop and leaves the gallery out" do
    files = Mix.Project.config()[:package][:files]
    assert "bin/workshop" in files
    refute "bin" in files

    for f <- files do
      refute f =~ "gallery", f
      refute f == "elm", f
    end
  end
end
