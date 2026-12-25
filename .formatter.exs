# Used by "mix format"
[
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"],
  plugins: [Spark.Formatter, Phoenix.LiveView.HTMLFormatter],
  import_deps: [:oban, :phoenix, :phoenix_live_view, :ash_postgres, :ash, :reactor]
]
