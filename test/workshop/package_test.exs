defmodule Workshop.PackageTest do
  @moduledoc """
  The hex package carries the library, never the dev-only gallery
  (docs/client.md, "The gallery"): `bin/gallery` and `elm/gallery` stay in
  the repository.
  """
  use ExUnit.Case, async: true

  test "the package names bin/workshop alone of bin/ and leaves the gallery out" do
    files = Mix.Project.config()[:package][:files]
    assert "bin/workshop" in files
    refute "bin" in files
    # The repository's own checks are not the host's: only bin/workshop ships.
    assert Enum.filter(files, &String.starts_with?(&1, "bin")) == ["bin/workshop"]

    for f <- files do
      refute f =~ "gallery", f
      refute f == "elm", f
    end
  end
end
