# AshStoreroom

A library for Shopify apps built on [Ash](https://ash-hq.org). It signs a
store in, keeps the store's keys encrypted and current, and turns Shopify's
webhooks into Ash actions.

Nothing is released yet. Today the library signs stores in, keeps their keys,
calls the Admin API and runs an action for each webhook. Embedded pages come
next.

## Install

The repository is private, so take the library from git:

```elixir
{:ash_storeroom, git: "https://github.com/udin-io/ash_storeroom.git", tag: "v0.1.0"}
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

[Receiving webhooks](docs/webhooks.md) shows how to list each topic with its
action. [Calling Shopify](docs/calling-shopify.md) covers paging, throttling and
tests.
