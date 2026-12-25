defmodule AshStoreroom.TestShops do
  @moduledoc false
  # Two apps' tables. `Store` declares nothing itself. `LegacyStore` is a table
  # that was there before the library: other column names, keys that may not be
  # empty, a status of its own, and a workspace that must exist.
  use Ash.Domain

  resources do
    resource AshStoreroom.TestShops.Store
    resource AshStoreroom.TestShops.LegacyStore
    resource AshStoreroom.TestShops.Note
    resource AshStoreroom.TestShops.Delivery
    resource AshStoreroom.TestShops.Product
    resource AshStoreroom.TestShops.Event
  end
end

defmodule AshStoreroom.TestShops.Store do
  @moduledoc false
  use Ash.Resource,
    domain: AshStoreroom.TestShops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStoreroom.Store, AshCloak]

  postgres do
    table "stores"
    repo AshStoreroom.TestRepo
  end

  cloak do
    vault(AshStoreroom.TestVault)
    attributes([:access_token, :refresh_token])
  end

  storeroom do
    app(AshStoreroom.TestApp)
  end

  actions do
    defaults [:read, update: :*]
  end

  # The widest bypass an app could have. It must not open the library's actions.
  policies do
    bypass always() do
      authorize_if always()
    end
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshStoreroom.TestShops.LegacyStore do
  @moduledoc false
  use Ash.Resource,
    domain: AshStoreroom.TestShops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshCloak, AshStoreroom.Store]

  postgres do
    table "legacy_installations"
    repo &__MODULE__.repo/2
  end

  cloak do
    vault(AshStoreroom.TestVault)
    attributes([:access_token, :refresh_token])
  end

  storeroom do
    app(AshStoreroom.OtherTestApp)
    installed_statuses([:active, :pixel_registered])
    tenant_attribute(:workspace_id)
  end

  actions do
    defaults [:read]

    create :install do
      accept [:plan]
      argument :workspace_name, :string
      upsert_fields [:workspace_id]
      change AshStoreroom.TestShops.CreateWorkspace
    end

    update :register_pixel do
      change set_attribute(:status, :pixel_registered)
    end
  end

  policies do
    policy action([:read, :register_pixel]) do
      authorize_if always()
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :access_token, :string,
      allow_nil?: false,
      sensitive?: true,
      source: :token_ct

    attribute :access_token_expires_at, :utc_datetime_usec,
      allow_nil?: false,
      source: :token_ends_at

    attribute :workspace_id, :uuid, allow_nil?: false
    attribute :plan, :string
  end

  # Apps can send their reads to a replica. A test sets `:replica` to a repo
  # that has not received the store yet.
  def repo(_resource, :read),
    do: Application.get_env(:ash_storeroom, :replica, AshStoreroom.TestRepo)

  def repo(_resource, :mutate), do: AshStoreroom.TestRepo
end

defmodule AshStoreroom.TestShops.CreateWorkspace do
  @moduledoc false
  # An app's own work inside `install`: a new store gets a workspace, and one
  # that comes back keeps its own.
  use Ash.Resource.Change

  alias Ash.Error.Changes.InvalidArgument
  alias AshStoreroom.TestShops.Note

  @impl true
  def change(changeset, _opts, context) do
    case AshStoreroom.Store.previous(changeset) do
      nil -> create(changeset, context)
      store -> Ash.Changeset.force_change_attribute(changeset, :workspace_id, store.workspace_id)
    end
  end

  defp create(changeset, context) do
    changeset =
      Ash.Changeset.force_change_attribute(changeset, :workspace_id, Ash.UUID.generate())

    name = Ash.Changeset.get_argument(changeset, :workspace_name) || "Unnamed"

    Ash.Changeset.after_action(changeset, fn _changeset, store ->
      if name == "fails" do
        {:error, InvalidArgument.exception(field: :workspace_name)}
      else
        Ash.create!(Note, %{text: "#{name} by #{context.actor.staff_id}"}, authorize?: false)
        {:ok, store}
      end
    end)
  end
end

defmodule AshStoreroom.TestShops.Note do
  @moduledoc false
  # Listens to the library's signals and writes each one down.
  use Ash.Resource,
    domain: AshStoreroom.TestShops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "notes"
    repo AshStoreroom.TestRepo
  end

  signals_in do
    from AshStoreroom.Signals do
      on :store_installed, :note_install, inputs: [:app, :shop_domain, :reinstalled]
      on :store_uninstalled, :note_uninstall, inputs: [:app, :shop_domain]
    end
  end

  actions do
    defaults [:read, create: [:text]]

    create :note_install do
      argument :app, :atom
      argument :shop_domain, :string
      argument :reinstalled, :boolean
      change AshStoreroom.TestShops.WriteNote
    end

    create :note_uninstall do
      argument :app, :atom
      argument :shop_domain, :string
      change AshStoreroom.TestShops.WriteNote
    end
  end

  policies do
    policy action([:note_install]) do
      authorize_if signal_in(AshStoreroom.Signals, :store_installed)
    end

    policy action([:note_uninstall]) do
      authorize_if signal_in(AshStoreroom.Signals, :store_uninstalled)
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :text, :string, public?: true
    create_timestamp :inserted_at
  end
end

defmodule AshStoreroom.TestShops.WriteNote do
  @moduledoc false
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    args = changeset.arguments

    event =
      case args do
        %{reinstalled: true} -> "reinstalled"
        %{reinstalled: false} -> "installed"
        _ -> "uninstalled"
      end

    Ash.Changeset.force_change_attribute(changeset, :text, "#{event} #{args.shop_domain}")
  end
end

defmodule AshStoreroom.TestShops.Delivery do
  @moduledoc false
  use Ash.Resource,
    domain: AshStoreroom.TestShops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStoreroom.Webhooks.Delivery]

  postgres do
    table "webhook_deliveries"
    repo AshStoreroom.TestRepo
  end

  actions do
    defaults [:read]
  end

  policies do
    bypass always() do
      authorize_if always()
    end
  end
end

defmodule AshStoreroom.TestShops.Product do
  @moduledoc false
  # A store's product. Each row belongs to one store.
  use Ash.Resource,
    domain: AshStoreroom.TestShops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "products"
    repo AshStoreroom.TestRepo
  end

  multitenancy do
    strategy :attribute
    attribute :store_id
  end

  actions do
    defaults [:read, :destroy, create: [:shopify_id, :title]]

    create :sync do
      argument :payload, :map, allow_nil?: false
      upsert? true
      upsert_identity :unique_shopify_id
      upsert_fields [:title]

      change fn changeset, _context ->
        payload = Ash.Changeset.get_argument(changeset, :payload)

        Ash.Changeset.force_change_attributes(changeset, %{
          shopify_id: payload["id"],
          title: payload["title"]
        })
      end
    end

    action :forget do
      argument :payload, :map, allow_nil?: false

      run fn input, context ->
        id = input.arguments.payload["id"]

        __MODULE__
        |> Ash.read!(actor: context.actor, tenant: context.tenant)
        |> Enum.filter(&(&1.shopify_id == id))
        |> Enum.each(&Ash.destroy!(&1, actor: context.actor, tenant: context.tenant))
      end
    end
  end

  policies do
    policy action([:sync, :forget]) do
      authorize_if AshStoreroom.Checks.Internal
    end

    policy action([:read, :destroy, :create]) do
      authorize_if expr(store_id == ^actor(:store_id))
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :store_id, :uuid, allow_nil?: false
    attribute :shopify_id, :integer, public?: true
    attribute :title, :string, public?: true
  end

  identities do
    identity :unique_shopify_id, [:shopify_id]
  end
end

defmodule AshStoreroom.TestShops.Event do
  @moduledoc false
  # Writes down what each action got.
  use Ash.Resource,
    domain: AshStoreroom.TestShops,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "events"
    repo AshStoreroom.TestRepo
  end

  actions do
    defaults [:read]

    create :write do
      accept [:topic, :shop_domain, :payload, :triggered_at, :stale?, :store_in_body?]
      change AshStoreroom.TestShops.FailOnRequest
    end
  end

  policies do
    policy action(:write) do
      authorize_if AshStoreroom.Checks.Internal
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :topic, :string, public?: true
    attribute :shop_domain, :string, public?: true
    attribute :payload, :map, public?: true
    attribute :triggered_at, :utc_datetime_usec, public?: true
    attribute :stale?, :boolean, public?: true, source: :stale
    attribute :store_in_body?, :boolean, public?: true, source: :store_in_body
  end
end

defmodule AshStoreroom.TestShops.FailOnRequest do
  @moduledoc false
  # Fails the way the test asks, with a shopper's email in the error.
  use Ash.Resource.Change

  alias Ash.Error.Changes.InvalidAttribute

  @impl true
  def change(changeset, _opts, _context) do
    email = "jane@example.com"

    case Application.get_env(:ash_storeroom, :fail_events) do
      nil ->
        changeset

      :error ->
        Ash.Changeset.add_error(
          changeset,
          InvalidAttribute.exception(field: :payload, value: email, message: "bad #{email}")
        )

      :raise ->
        String.to_existing_atom(email <> " raises")

      :throw ->
        throw(email)

      :exit ->
        GenServer.call(:nobody_here, {:mail, email})

      watch when is_function(watch, 0) ->
        watch.()
        changeset
    end
  end
end

defmodule AshStoreroom.OtherTestWebhooks do
  @moduledoc false
  # Lists no more than it must, on the app whose tables are its own.
  use AshStoreroom.Webhooks

  alias AshStoreroom.TestShops.Event

  webhooks do
    app(AshStoreroom.OtherTestApp)
    delivery AshStoreroom.TestShops.Delivery

    on("orders/paid", Event, :write, fields: ["id"], transform: {Kernel, :is_map, []})
    on("orders/create", Event, :write, fields: ["id"])

    privacy("customers/data_request", Event, :write)
    privacy("customers/redact", Event, :write)
    privacy("shop/redact", Event, :write)
  end
end

defmodule AshStoreroom.TestWebhooks do
  @moduledoc false
  use AshStoreroom.Webhooks

  alias AshStoreroom.TestShops.{Event, Product}

  webhooks do
    app(AshStoreroom.TestApp)
    delivery AshStoreroom.TestShops.Delivery

    on("products/update", Product, :sync, fields: ["id", "title"])
    on("products/delete", Product, :forget, fields: ["id"])
    on "app/uninstalled", Event, :write
    on("shop/update", Event, :write, fields: ["myshopify_domain"])

    on("orders/create", Event, :write,
      fields: ["id", "customer.email", "line_items.sku"],
      transform: &__MODULE__.hash_email/1
    )

    privacy("customers/data_request", Event, :write, fields: ["orders_requested"])
    privacy("customers/redact", Event, :write, fields: ["orders_to_redact"])
    privacy("shop/redact", Event, :write)
  end

  def hash_email(%{"customer" => %{"email" => email}} = payload) do
    hash = :sha256 |> :crypto.hash(email) |> Base.encode16(case: :lower)
    put_in(payload["customer"]["email"], hash)
  end

  def hash_email(payload), do: payload
end
