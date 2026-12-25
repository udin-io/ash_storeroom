defmodule ExampleWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :embedded do
    plug :accepts, ["html"]
    plug :put_root_layout, html: {ExampleWeb.Layouts, :root}
    plug :put_secure_browser_headers
    plug AshStoreroom.Plug, app: Example.Storeroom
  end

  scope "/", ExampleWeb do
    pipe_through :embedded

    live_session :embedded,
      on_mount: {AshStoreroom.Live, Example.Storeroom},
      session: {AshStoreroom.Live, :session, []} do
      live "/", GreetingLive
      live "/hours", HoursLive
      live "/products", ProductsLive
      live "/orders", OrdersLive
    end
  end
end
