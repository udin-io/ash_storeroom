# AshStoreroom

A library for Shopify apps built on [Ash](https://ash-hq.org). It signs a
store in, keeps the store's keys encrypted and current, and turns Shopify's
webhooks into Ash actions.

Nothing is released yet. Today the library calls a store's Admin API and
checks Shopify's signatures.

## Install

The repository is private, so take the library from git:

```elixir
{:ash_storeroom, git: "https://github.com/udin-io/ash_storeroom.git", tag: "v0.1.0"}
```

## Describe your app

```elixir
defmodule MyApp.Storeroom do
  use AshStoreroom.App, otp_app: :my_app
end
```

```elixir
# config/runtime.exs
config :my_app, MyApp.Storeroom,
  client_id: System.fetch_env!("SHOPIFY_CLIENT_ID"),
  client_secret: System.fetch_env!("SHOPIFY_CLIENT_SECRET")
```

## Call a store

```elixir
connection = AshStoreroom.Connection.new(MyApp.Storeroom, "shoes.myshopify.com", key)

AshStoreroom.query(connection, "query { shop { name } }")
# => {:ok, %{"shop" => %{"name" => "Shoes"}}}
```

[Calling Shopify](docs/calling-shopify.md) covers paging, throttling and
tests.
