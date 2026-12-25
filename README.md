# AshStoreroom

A library for Shopify apps built on [Ash](https://ash-hq.org). It signs a
store in, keeps the store's keys encrypted and current, and turns Shopify's
webhooks into Ash actions.

This is a release candidate, and names may still change before 0.1.0. No page
has opened inside a real Shopify admin yet; the tests use a stand-in. The
library signs stores in, keeps their keys, calls
the Admin API, runs an action for each webhook, and keeps LiveView pages inside
the Shopify admin signed in.

## Install

Add it to your dependencies. Mix takes a release candidate only when you name
it:

```elixir
{:ash_storeroom, "~> 0.1.0-rc.0"}
```

## Describe your app

```elixir
defmodule MyApp.Storeroom do
  use AshStoreroom.App, otp_app: :my_app, store: MyApp.Shops.Store
end
```

```elixir
# config/runtime.exs
config :my_app, MyApp.Storeroom,
  client_id: System.fetch_env!("SHOPIFY_CLIENT_ID"),
  client_secret: System.fetch_env!("SHOPIFY_CLIENT_SECRET")
```

## Sign a store in and call it

[Signing stores in](docs/stores.md) shows the store resource. After that:

```elixir
{:ok, store} = AshStoreroom.install(MyApp.Storeroom, id_token)

AshStoreroom.query(store, "query { shop { name } }")
# => {:ok, %{"shop" => %{"name" => "Shoes"}}}
```

## Act as the staff member

The store's key may do all that the app may. A call can use the key of the
person at the page instead, and then Shopify refuses what they may not do:

```elixir
AshStoreroom.query(store, "mutation { ... }",
  as_staff: {socket.assigns.current_actor, params["id_token"]}
)
# => {:error, %AshStoreroom.Error{reason: :forbidden}}
```

[Pages inside the Shopify admin](docs/embedded-pages.md) shows how a button
brings the fresh ID token.

## More

[Receiving webhooks](docs/webhooks.md) shows how to list each topic with its
action. [Pages inside the Shopify admin](docs/embedded-pages.md) covers your
LiveViews, the menu and the save bar. [Calling Shopify](docs/calling-shopify.md) covers paging, throttling and
tests.

## Try it

`example/` is a small app that uses all of it. It runs on your machine with a
stand-in for the Shopify admin, and needs no store.
