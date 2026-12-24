import Config

config :example,
  ecto_repos: [Example.Repo],
  ash_domains: [Example.Shops],
  # The stand-in for the Shopify admin. `config/runtime.exs` turns it off when
  # you give the app real credentials, and production needs them.
  stand_in: config_env() != :prod

config :example, Example.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "ash_storeroom_example_#{config_env()}#{System.get_env("MIX_TEST_PARTITION")}"

config :example, Example.Storeroom,
  client_id: "example-client-id",
  client_secret: "example-client-secret-0001",
  req_options: [plug: ExampleWeb.StandIn.Shopify]

config :example, ExampleWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT", "4000"))],
  server: true,
  secret_key_base: String.duplicate("only-for-this-example-", 4),
  live_view: [signing_salt: "only-for-this-example"],
  render_errors: [formats: [html: ExampleWeb.Layouts], layout: false],
  pubsub_server: Example.PubSub

config :example, Oban,
  repo: Example.Repo,
  queues: [default: 5],
  plugins: [
    {Oban.Plugins.Cron,
     crontab: [
       {"20 3 * * *", AshStoreroom.Workers.KeepAlive,
        args: %{app: "Example.Storeroom"}, queue: :default},
       {"40 3 * * *", AshStoreroom.Webhooks.Prune,
        args: %{webhooks: "Example.Webhooks"}, queue: :default}
     ]}
  ]

# The library refuses to open a page while Phoenix would log its token.
config :phoenix, :filter_parameters, ["password", "id_token"]
config :phoenix, :json_library, JSON

config :ash, default_string_length_count: :codepoints

if config_env() == :test, do: import_config("test.exs")
