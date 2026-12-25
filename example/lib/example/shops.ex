defmodule Example.Shops do
  use Ash.Domain

  resources do
    resource Example.Shops.Store
    resource Example.Shops.WebhookDelivery
    resource Example.Shops.Product
    resource Example.Shops.PrivacyRequest
  end
end

defmodule Example.Shops.Store do
  use Ash.Resource,
    domain: Example.Shops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStoreroom.Store, AshCloak]

  postgres do
    table "stores"
    repo Example.Repo
  end

  cloak do
    vault(Example.Vault)
    attributes([:access_token, :refresh_token])
  end

  storeroom do
    app(Example.Storeroom)
  end

  actions do
    defaults [:read]

    update :save_hours do
      accept [:open_days, :delivery, :note]
    end

    update :save_greeting do
      accept [:greeting]

      validate string_length(:greeting, max: 60) do
        message "Use 60 characters or fewer"
      end
    end
  end

  policies do
    policy action([:read, :save_greeting, :save_hours]) do
      authorize_if expr(id == ^actor(:store_id))
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :greeting, :string, public?: true
    attribute :open_days, {:array, :string}, public?: true, default: []
    attribute :delivery, :string, public?: true, default: "post"
    attribute :note, :string, public?: true
  end
end

defmodule Example.Shops.WebhookDelivery do
  use Ash.Resource,
    domain: Example.Shops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStoreroom.Webhooks.Delivery]

  postgres do
    table "webhook_deliveries"
    repo Example.Repo
  end
end

defmodule Example.Shops.Product do
  use Ash.Resource,
    domain: Example.Shops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  require Ash.Query

  postgres do
    table "products"
    repo Example.Repo
  end

  multitenancy do
    strategy :attribute
    attribute :store_id
  end

  actions do
    defaults [:read, :destroy]

    create :sync do
      argument :payload, :map, allow_nil?: false
      upsert? true
      upsert_identity :unique_shopify_id
      upsert_fields [:title]

      change fn changeset, _context ->
        %{"id" => id, "title" => title} = Ash.Changeset.get_argument(changeset, :payload)
        Ash.Changeset.force_change_attributes(changeset, %{shopify_id: id, title: title})
      end
    end

    action :forget do
      argument :payload, :map, allow_nil?: false

      run fn input, context ->
        id = input.arguments.payload["id"]
        scope = context.actor

        __MODULE__
        |> Ash.Query.filter(shopify_id == ^id)
        |> Ash.bulk_destroy!(:destroy, %{}, scope: scope)

        :ok
      end
    end
  end

  policies do
    policy action([:sync, :forget]) do
      authorize_if AshStoreroom.Checks.Internal
    end

    policy action([:read, :destroy]) do
      authorize_if expr(store_id == ^actor(:store_id))
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :store_id, :uuid, allow_nil?: false
    attribute :shopify_id, :integer, allow_nil?: false, public?: true
    attribute :title, :string, public?: true
  end

  identities do
    identity :unique_shopify_id, [:shopify_id]
  end
end

defmodule Example.Shops.PrivacyRequest do
  # This app keeps nothing about shoppers, so it only writes down that Shopify
  # asked. A real app erases or reports here.
  use Ash.Resource,
    domain: Example.Shops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "privacy_requests"
    repo Example.Repo
  end

  actions do
    create :record do
      accept [:topic, :shop_domain]
    end
  end

  policies do
    policy action(:record) do
      authorize_if AshStoreroom.Checks.Internal
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :topic, :string, public?: true
    attribute :shop_domain, :string, public?: true
    create_timestamp :inserted_at
  end
end
