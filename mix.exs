defmodule AshStoreroom.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/udin-io/ash_storeroom"

  def project do
    [
      app: :ash_storeroom,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      description: description(),
      package: package(),
      docs: docs(),
      name: "AshStoreroom",
      source_url: @source_url
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:ex_doc, "~> 0.40", only: [:dev]},
      {:usage_rules, "~> 1.0", only: [:dev, :test]},
      {:sobelow, "~> 0.20", only: [:dev, :test]},
      {:mix_audit, "~> 2.0", only: [:dev, :test]},
      {:credo, "~> 1.0", only: [:dev, :test]},
      {:plug, "~> 1.0"},
      {:req, "~> 0.7"}
    ]
  end

  defp description do
    """
    Signs a Shopify store in to an Ash app, keeps the store's keys encrypted
    and current, and turns Shopify's webhooks into Ash actions.
    """
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib docs .formatter.exs mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: ["README.md", "docs/calling-shopify.md", "CHANGELOG.md", "LICENSE"],
      groups_for_extras: [Guides: ~r{docs/.+\.md}],
      source_ref: "v#{@version}"
    ]
  end
end
