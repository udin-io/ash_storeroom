import Config

port = String.to_integer(System.get_env("TEST_SERVER_PORT", "4902"))

config :example, Example.Repo, pool: Ecto.Adapters.SQL.Sandbox
config :example, ExampleWeb.Endpoint, http: [ip: {127, 0, 0, 1}, port: port]
config :example, Oban, testing: :inline, queues: false, plugins: false

config :phoenix_test,
  otp_app: :example,
  endpoint: ExampleWeb.Endpoint,
  base_url: "http://localhost:#{port}",
  playwright: [assets_dir: ".", screenshot_dir: "screenshots"]

config :logger, level: :warning
