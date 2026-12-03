defmodule Workshop.MixProject do
  use Mix.Project

  @version "0.6.0"

  def project do
    [
      app: :workshop,
      version: @version,
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "A private chat inside a Phoenix app where role-holders talk to a development agent.",
      package: [
        licenses: ["MIT"],
        files:
          ~w(lib bin/workshop bin/check bin/check-client docs skills mix.exs README.md CHANGELOG.md LICENSE)
      ],
      docs: [main: "readme", extras: ["README.md", "CHANGELOG.md"]]
    ]
  end

  def application do
    [
      mod: {Workshop.Application, []},
      extra_applications: [:logger, :crypto, :inets, :ssl]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.7"},
      {:phoenix_pubsub, "~> 2.1"},
      {:plug, "~> 1.15"},
      {:ecto_sql, "~> 3.11"},
      {:postgrex, "~> 0.17"},
      {:jason, "~> 1.4"},
      # Only to serve the test endpoint to bin/workshop in one test.
      {:bandit, "~> 1.5", only: :test}
    ]
  end
end
