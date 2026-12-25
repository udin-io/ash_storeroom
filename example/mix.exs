defmodule Example.MixProject do
  use Mix.Project

  def project do
    [
      app: :example,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: false,
      aliases: aliases(),
      deps: deps()
    ]
  end

  def application, do: [mod: {Example.Application, []}, extra_applications: [:logger]]

  defp deps do
    [
      {:ash_storeroom, path: ".."},
      {:ash_phoenix, "~> 2.0"},
      {:bandit, "~> 1.16"},
      {:phoenix_test_playwright, "~> 0.19", only: :test, runtime: false},
      {:simple_sat, "~> 0.1"},
      {:sourceror, "~> 1.8", only: [:dev, :test]}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.create --quiet", "ecto.migrate --quiet"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"]
    ]
  end
end
