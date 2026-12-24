defmodule AshStoreroom.Webhooks do
  @moduledoc """
  Lists the webhooks your app acts on, and the Ash action each one runs.

      defmodule MyApp.Webhooks do
        use AshStoreroom.Webhooks

        webhooks do
          app MyApp.Storeroom
          delivery MyApp.Shops.WebhookDelivery

          on "products/update", MyApp.Catalog.Product, :sync, fields: ["id", "title"]
          on "products/delete", MyApp.Catalog.Product, :forget, fields: ["id"]

          privacy "customers/data_request", MyApp.Privacy.Request, :report_customer
          privacy "customers/redact", MyApp.Privacy.Request, :erase_customer
          privacy "shop/redact", MyApp.Privacy.Request, :erase_store
        end
      end

  `AshStoreroom.Webhooks.Plug` receives them. The module does not compile
  without all three privacy topics.

  The library handles `app/uninstalled` itself: it marks the store and clears
  its keys. Add an `on "app/uninstalled"` line for work of your own, which
  runs before the keys go.

  ## The action

  An action is a create action or a generic action. It gets each of these that
  it declares as an argument, or accepts:

    * `payload` - a map with the fields you named
    * `topic` and `shop_domain`
    * `triggered_at` - when Shopify says it happened, or nil
    * `stale?` - whether that was before the store's current install. Only a
      privacy action can get true.
    * `store_in_body?` - whether the signed body names the store. Shopify does
      not sign the headers, and for many topics only a header names the store.

  Its actor is an `AshStoreroom.Actor`, and its tenant is the store's
  `tenant_attribute` (see `AshStoreroom.Store`). Both are for one store, so a
  multitenant resource cannot reach another store's rows. Authorize it with
  `AshStoreroom.Checks.Internal`.

  A privacy action also runs for a store that has no row. Its tenant is then
  nil, so find the rows by `shop_domain` there.

  The action must be safe to run twice. The actions of `app/uninstalled` and
  `shop/redact` run inside the store's lock and get 30 seconds. Start a job of
  your own in them for longer work.
  """

  use Spark.Dsl, default_extensions: [extensions: [AshStoreroom.Webhooks.Dsl]]
end

defmodule AshStoreroom.Webhooks.Info do
  @moduledoc false
  use Spark.InfoGenerator, extension: AshStoreroom.Webhooks.Dsl, sections: [:webhooks]

  def route(webhooks, topic), do: Enum.find(webhooks(webhooks), &(&1.topic == topic))
end
