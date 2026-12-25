import Config

# With credentials of your own, the app talks to Shopify and not to the
# stand-in. See README.md.
if client_id = System.get_env("SHOPIFY_CLIENT_ID") do
  uri = URI.parse(System.fetch_env!("APP_URL"))

  config :example, stand_in: false

  config :example, Example.Storeroom,
    client_id: client_id,
    client_secret: System.fetch_env!("SHOPIFY_CLIENT_SECRET"),
    req_options: []

  config :example, ExampleWeb.Endpoint,
    url: [scheme: uri.scheme, host: uri.host, port: uri.port],
    check_origin: [System.fetch_env!("APP_URL")]
else
  # The stand-in's client secret is in this repository.
  if config_env() == :prod, do: raise("set SHOPIFY_CLIENT_ID")
end
