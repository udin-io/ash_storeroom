# Signing stores in and keeping their keys

One resource of yours holds a row for each store. The library adds the
columns and actions it needs, encrypts the keys and renews them.

## Set it up

You need Postgres, Oban and a [Cloak](https://hexdocs.pm/cloak) vault. Use an
AES-GCM cipher in the vault. Cloak's AES-CTR cipher does not notice a changed
value.

```elixir
defmodule MyApp.Shops.Store do
  use Ash.Resource,
    domain: MyApp.Shops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStoreroom.Store, AshCloak]

  postgres do
    table "stores"
    repo MyApp.Repo
  end

  cloak do
    vault MyApp.Vault
    attributes [:access_token, :refresh_token]
  end

  storeroom do
    app MyApp.Storeroom
  end

  attributes do
    uuid_primary_key :id
  end
end
```

```elixir
defmodule MyApp.Storeroom do
  use AshStoreroom.App, otp_app: :my_app, store: MyApp.Shops.Store
end
```

Then make the table with `mix ash.codegen add_stores`.

The resource does not compile when a key is not encrypted, when it has no
policies, or when it is not in Postgres.

## Sign a store in

App Bridge gives your page an ID token. `AshStoreroom.install/4` checks it,
trades it for keys and saves the store:

```elixir
AshStoreroom.install(MyApp.Storeroom, id_token)
# => {:ok, %MyApp.Shops.Store{shop_domain: "shoes.myshopify.com", status: :active}}
```

Call it each time someone opens the app. A store whose keys still work comes
back at once, with no call to Shopify. The library goes by the dates it stored.

## Do your own work in the same step

Declare `install` on the resource and add your changes:

```elixir
create :install do
  accept [:plan]
  change MyApp.Shops.Changes.CreateWorkspace
end
```

```elixir
AshStoreroom.install(MyApp.Storeroom, id_token, %{plan: "free"})
```

Your changes run in the same transaction, so when one fails the library saves
no keys. Two things to know:

- `AshStoreroom.Store.previous(changeset)` is the store's row from before, or
  nil for a new store. Use it to give a returning store its old workspace.
- The library holds the store's lock and a database connection meanwhile.
  Start a job for a call to another service.

When your change fails, the new keys are lost, and Shopify has already ended
the older refresh token. The next visit fetches new keys. After a failed
`AshStoreroom.store_tokens/5` for a store that was still signed in, the old
access token goes on working until it ends, within the hour. The store then
needs a visit.

## Use a table you already have

Declare the attributes whose columns have other names, and the library leaves
them alone:

```elixir
attribute :access_token, :string, source: :token_ct
attribute :access_token_expires_at, :utc_datetime_usec, source: :token_ends_at
```

The key columns hold what AshCloak writes. Values another library encrypted
need a data migration first.

Keys that a store got before your app asked for expiring ones have no refresh
token. The library cannot renew them, so such a store counts as needing a
visit: it gets new keys the next time someone opens the app. Plan for that
before you switch an app that has live stores.

When `status` has values of your own, say which ones mean the store has the
app:

```elixir
storeroom do
  app MyApp.Storeroom
  installed_statuses [:active, :trial]
  uninstalled_status :removed
end
```

A store that already has one of the `installed_statuses` keeps it when it
signs in again.

## Call Shopify

Pass the store to `AshStoreroom.query/3`:

```elixir
AshStoreroom.query(store, "query { shop { name } }")
```

An access token lasts an hour. The library renews it when it has less than 5
minutes left. Two processes that ask at the same moment make one renewal,
because the first holds the store's lock while the second waits. The holder
keeps one database connection for as long as Shopify takes, at most 9 seconds.
A process that waits keeps none, unless it asks from inside a transaction of
its own. So do not call Shopify inside a transaction.

## Keep idle stores signed in

A refresh token ends 90 days after Shopify issued it. Add the daily job to
Oban's cron, in a queue you run, and the library renews each installed store
in its last 14 days:

```elixir
{"20 3 * * *", AshStoreroom.Workers.KeepAlive,
 args: %{app: "MyApp.Storeroom"}, queue: :default}
```

When Shopify refuses a refresh token, the library sets `needs_reopen_at` and
returns the `:needs_reopen` error. The store gets new keys when someone opens
the app. Nothing else can bring it back.

## Know when a store comes or goes

Listen to `AshStoreroom.Signals` from any resource:

```elixir
signals_in do
  from AshStoreroom.Signals do
    on :store_installed, :start_sync
    on :store_uninstalled, :stop_sync
  end
end
```

## A sign-in of your own

An app that also signs stores in by a redirect gets keys itself. Hand them
over with `AshStoreroom.store_tokens/5`, and ask Shopify inside the function:

```elixir
AshStoreroom.store_tokens(MyApp.Storeroom, shop, fn ->
  MyApp.ShopifyOAuth.exchange_code(shop, code)
end)
```

Each sign-in ends the store's older refresh tokens. Inside the function the library
holds the store's lock, so the pair it saves last is the pair Shopify issued
last.

## Who may do what

Only the library runs `install`, `store_tokens`, `uninstall`,
`require_reopen` and `storeroom_read`. It refuses them to every actor, a
policy bypass of yours included. Your policies decide everything else on the
resource. Give nobody a read action that loads `access_token` or
`refresh_token`.
