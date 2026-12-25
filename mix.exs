defmodule AshStoreroom.MixProject do
  use Mix.Project

  @version "0.1.0-rc.0"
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
      source_url: @source_url,
      aliases: aliases()
    ]
  end

  def application do
    [mod: {AshStoreroom.Application, []}, extra_applications: [:logger, :crypto]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:lazy_html, "~> 0.1", only: [:test]},
      {:phoenix_live_view, "~> 1.1"},
      {:phoenix, "~> 1.8 and >= 1.8.3"},
      {:simple_sat, "~> 0.1", only: [:dev, :test]},
      {:oban, "~> 2.18"},
      {:ash_postgres, "~> 2.15"},
      {:cloak, "~> 1.1"},
      {:ash_cloak, "~> 0.4"},
      {:sourceror, "~> 1.8", only: [:dev, :test]},
      {:ash, "~> 3.42"},
      {:ex_doc, "~> 0.40", only: [:dev]},
      {:usage_rules, "~> 1.0", only: [:dev, :test]},
      {:sobelow, "~> 0.20", only: [:dev, :test]},
      {:mix_audit, "~> 2.0", only: [:dev, :test]},
      {:credo, "~> 1.0", only: [:dev, :test]},
      {:plug, "~> 1.16"},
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
      files:
        ~w(lib assets package.json docs .formatter.exs mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: [
        "README.md",
        "docs/stores.md",
        "docs/webhooks.md",
        "docs/embedded-pages.md",
        "docs/calling-shopify.md",
        "CHANGELOG.md",
        "LICENSE"
      ],
      groups_for_extras: [Guides: ~r{docs/.+\.md}],
      source_ref: "v#{@version}"
    ]
  end

  # The test database is `AshStoreroom.TestRepo`; the library has none.
  defp aliases do
    [test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"]]
  end
end
