# Receiving Shopify's webhooks

You list each topic with the Ash action it runs. The library checks the
signature, saves the webhook once, answers Shopify and runs the action in a
job.

## Set it up

Add a resource that remembers which webhooks arrived, and run `mix
ash.codegen add_webhook_deliveries`:

```elixir
defmodule MyApp.Shops.WebhookDelivery do
  use Ash.Resource,
    domain: MyApp.Shops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStoreroom.Webhooks.Delivery]

  postgres do
    table "webhook_deliveries"
    repo MyApp.Repo
  end
end
```

List the topics:

```elixir
defmodule MyApp.Webhooks do
  use AshStoreroom.Webhooks

  webhooks do
    app MyApp.Storeroom
    delivery MyApp.Shops.WebhookDelivery

    on "products/update", MyApp.Catalog.Product, :sync, fields: ["id", "title", "variants.sku"]
    on "products/delete", MyApp.Catalog.Product, :forget, fields: ["id"]

    privacy "customers/data_request", MyApp.Privacy.Request, :report_customer,
      fields: ["customer.id", "orders_requested"]

    privacy "customers/redact", MyApp.Privacy.Request, :erase_customer,
      fields: ["customer.id", "orders_to_redact"]

    privacy "shop/redact", MyApp.Privacy.Request, :erase_store
  end
end
```

Receive them in your endpoint, before `Plug.Parsers`:

```elixir
plug AshStoreroom.Webhooks.Plug, webhooks: MyApp.Webhooks, at: "/webhooks/shopify"

plug Plug.Parsers, ...
```

Delete old records once a day, in a queue you run:

```elixir
{"40 3 * * *", AshStoreroom.Webhooks.Prune,
 args: %{webhooks: "MyApp.Webhooks"}, queue: :default}
```

Subscribe to the topics in your `shopify.app.toml`, with the same address for
the three `compliance_topics`.

## Write an action

The action gets the values it declares, as arguments or accepted attributes:
`payload`, `topic`, `shop_domain`, `triggered_at`, `stale?` and
`store_in_body?`.

```elixir
create :sync do
  argument :payload, :map, allow_nil?: false
  upsert? true
  upsert_identity :unique_shopify_id
  change MyApp.Catalog.Changes.FromShopify
end

policies do
  policy action(:sync) do
    authorize_if AshStoreroom.Checks.Internal
  end
end
```

Its actor is the store (`AshStoreroom.Actor`) and its tenant is the store's
`tenant_attribute`, the primary key unless you set one. A failed action runs
again, up to 10 times. If you drop a topic, its waiting jobs are cancelled.

**Make it safe to run twice.** Shopify signs the body and not the topic, the id
or the time. Someone who holds one signed body could send it again with another
id.

**Do not trust the order.** Shopify does not promise it. Compare `updated_at`
with what you stored, or start from the id and ask Shopify.

**Start a job for a long erase.** The actions of `app/uninstalled` and
`shop/redact` run inside the store's lock, in one transaction, and get 30
seconds. A job your action starts there begins once that transaction is over.

**Expect no tenant in a privacy action.** Shopify also asks about a store whose
row you have deleted. The tenant is then nil, so find the rows by `shop_domain`.

## Keep less

A job holds only the `fields` you name. Without `fields` the action gets an
empty map. Name `customer.id` and not `customer`, because a field that holds an
object comes whole. `transform` changes the kept fields before the library
saves them:

```elixir
on "orders/create", MyApp.Sales.Order, :count,
  fields: ["id", "email"],
  transform: &MyApp.Privacy.hash_email/1
```

Oban keeps finished jobs until its pruner deletes them. Its own logger,
`Oban.Telemetry.attach_default_logger/1`, writes each job's arguments to the
log, so do not use it when you keep personal data. A job that fails keeps the
kind of its error and never the values.

## What the library does by itself

- **A repeated webhook** gets 200 and runs nothing.
- **`app/uninstalled`** marks the store and clears its keys, whether you list it
  or not. An action of yours runs first, in the same transaction. When it fails
  10 times, the library marks the store anyway.
- **A webhook from before the store's current install** is skipped, and so is
  one for a store that does not have the app. The two customer topics always
  run, and `stale?` tells your action.
- **`shop/redact`** runs only when the store does not have the app. A store that
  came back within the 48 hours keeps its data. The log warns you, because the
  same happens when the uninstall webhook never arrived. The library does not
  delete the store's row. Your action does.
- **A body that does not fit its topic** gets 401. A full product update sent as
  `products/delete` deletes nothing.

Some topics cannot be told apart, so a person who holds a body Shopify signed
can do harm with it:

- `shop/update` and `app/uninstalled` have the same body. The library does not
  ask Shopify first, so such a body can sign a store out until someone opens the
  app again. A `shop/redact` body from an earlier uninstall then erases its
  data. Never log a webhook's body together with its signature.
- `companies/delete` has the body of `companies/update`. Before your action
  deletes something for such a topic, ask Shopify whether it is gone.
- `include_fields` in a subscription can cut `products/update` down to its id,
  which is all `products/delete` holds. Keep one more field.

For many topics only a header names the store, and Shopify does not sign the
headers. `store_in_body?` tells your action which case it has. The three
privacy topics and `app/uninstalled` always name the store in the body.

## Test it

`shopify app webhook trigger` may send Shopify's sample bodies. In the
documented samples `app/uninstalled` names no store and the privacy topics name
`{shop}.myshopify.com`, and the library refuses both. Sign a body of your own:

```elixir
body = JSON.encode!(%{"id" => 1, "title" => "Boots"})

conn
|> put_req_header("x-shopify-topic", "products/update")
|> put_req_header("x-shopify-shop-domain", "shoes.myshopify.com")
|> put_req_header("x-shopify-webhook-id", "1")
|> put_req_header("x-shopify-hmac-sha256", AshStoreroom.Test.sign(MyApp.Storeroom, body))
|> post("/webhooks/shopify", body)
```
