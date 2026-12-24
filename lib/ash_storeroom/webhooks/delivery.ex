defmodule AshStoreroom.Webhooks.Delivery do
  @moduledoc """
  An extension for the resource that remembers which webhooks arrived, so one
  that Shopify sends twice runs its action once.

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

  It adds the attributes `id`, `webhook_id`, `topic`, `shop_domain`,
  `triggered_at` and `inserted_at`, and three actions only the library can run:
  `record`, `prune` and `storeroom_read`. A row holds nothing else from the webhook.

  Its repo must be the one Oban uses, because the row and its job are saved
  together. Each `AshStoreroom.Webhooks` module needs a resource of its own.
  """

  use Spark.Dsl.Extension, transformers: [AshStoreroom.Webhooks.Transformers.AddDelivery]
end
