defmodule Pluck.MixProject do
  use Mix.Project

  @version "0.5.0"

  def project do
    [
      app: :pluck,
      version: @version,
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      description:
        "Tracks which tests check which function, so AI agents and developers can find the tests " <>
          "a function already has before adding another. A test names the function it checks, and " <>
          "fails if it never calls it.",
      deps: deps(),
      package: package(),
      docs: docs(),
      source_url: "https://github.com/kyroco/pluck"
    ]
  end

  def application, do: [mod: {Pluck.Application, []}]

  def cli,
    do: [
      preferred_envs: [
        "pluck.callers": :test,
        "pluck.check": :test,
        "pluck.itall": :test,
        "pluck.tests": :test
      ]
    ]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: :test, runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/kyroco/pluck"},
      files: ~w(lib credo mix.exs README.md LICENSE CHANGELOG.md .formatter.exs)
    ]
  end

  defp docs do
    [main: "readme", extras: ["README.md", "CHANGELOG.md", "LICENSE"], source_ref: "v#{@version}"]
  end
end
