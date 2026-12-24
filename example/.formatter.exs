[
  import_deps: [:ash, :ash_postgres, :phoenix, :phoenix_live_view, :ash_storeroom],
  plugins: [Spark.Formatter, Phoenix.LiveView.HTMLFormatter],
  inputs: ["*.exs", "{config,lib,test}/**/*.{ex,exs}"]
]
