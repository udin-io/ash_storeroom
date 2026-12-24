defmodule Example.Storeroom do
  use AshStoreroom.App, otp_app: :example, store: Example.Shops.Store
end

defmodule Example.Webhooks do
  use AshStoreroom.Webhooks

  alias Example.Shops.{PrivacyRequest, Product}

  webhooks do
    app(Example.Storeroom)
    delivery Example.Shops.WebhookDelivery

    on("products/update", Product, :sync, fields: ["id", "title"])
    on("products/delete", Product, :forget, fields: ["id"])

    privacy("customers/data_request", PrivacyRequest, :record)
    privacy("customers/redact", PrivacyRequest, :record)
    privacy("shop/redact", PrivacyRequest, :record)
  end
end
