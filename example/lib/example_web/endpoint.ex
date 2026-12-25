defmodule ExampleWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :example

  socket "/live", Phoenix.LiveView.Socket

  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  # This app has no build step: the browser loads each package's own module.
  plug Plug.Static, at: "/js/phoenix", from: {:phoenix, "priv/static"}
  plug Plug.Static, at: "/js/live_view", from: {:phoenix_live_view, "priv/static"}

  @library Path.expand("../../../assets/js", __DIR__)
  plug Plug.Static, at: "/js/storeroom", from: @library
  plug Plug.Static, at: "/js/app", from: Path.expand("../../assets", __DIR__)

  plug AshStoreroom.Webhooks.Plug, webhooks: Example.Webhooks, at: "/webhooks/shopify"
  plug Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"]
  plug ExampleWeb.StandIn
  plug ExampleWeb.Router
end
