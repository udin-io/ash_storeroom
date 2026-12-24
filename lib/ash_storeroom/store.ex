defmodule AshStoreroom.Store do
  @moduledoc """
  An extension for the resource that holds one row for each store.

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

  ## What it adds

  Attributes, unless the resource already has them: `shop_domain`,
  `access_token`, `refresh_token`, `access_token_expires_at`,
  `refresh_token_expires_at`, `status`, `installed_at`, `signed_in_at`,
  `uninstalled_at` and `needs_reopen_at`, and an identity on `shop_domain`. A table whose columns
  have other names keeps them: declare the attribute yourself with Ash's
  `source`.

    * `installed_at` is when the current install began. New keys do not change it.
    * `signed_in_at` is when the store last signed in and got new keys.
    * `needs_reopen_at` is set when Shopify refuses the refresh token. The
      store gets new keys the next time someone opens the app.

  Actions that only the library can run: `install`, `store_tokens`,
  `uninstall`, `require_reopen` and `storeroom_read`. Your own policies do not
  apply to them.

  ## Your own work inside `install`

  Declare the action with your changes, inputs and arguments, and the library
  adds its part:

      create :install do
        accept [:plan]
        change MyApp.Shops.Changes.CreateWorkspace
      end

  Your changes run in the same transaction. When one fails, no key is saved.
  `previous/1` gives your change the store's row from before, so a store that
  comes back keeps its workspace. The transaction holds a database connection
  and the store's lock, so start a job for anything slow.

  A second `install` of a store overwrites the attributes you `accept`. Name
  any other attribute your changes set in `upsert_fields`, or it keeps its old
  value.
  """

  @storeroom %Spark.Dsl.Section{
    name: :storeroom,
    describe: "Keeps a Shopify store's keys in this resource.",
    examples: [
      """
      storeroom do
        app MyApp.Storeroom
      end
      """
    ],
    schema: [
      app: [
        type: :atom,
        required: true,
        doc: "The module that uses `AshStoreroom.App`."
      ],
      installed_statuses: [
        type: {:wrap_list, :atom},
        default: [:active],
        doc: """
        The values of `status` that mean the store has the app. A new store gets the first one, and
        a store that already has one of them keeps it.
        """
      ],
      uninstalled_status: [
        type: :atom,
        default: :uninstalled,
        doc: "The value of `status` once the store removes the app."
      ],
      tenant_attribute: [
        type: :atom,
        doc: """
        The store's attribute that is the tenant of its other rows, such as `:workspace_id`. The \
        default is the primary key. Webhook actions and embedded pages run with this tenant.
        """
      ]
    ]
  }

  use Spark.Dsl.Extension,
    sections: [@storeroom],
    transformers: [
      AshStoreroom.Store.Transformers.AddStore,
      AshStoreroom.Store.Transformers.KeepSources
    ]

  alias AshStoreroom.Store.Internal

  @doc """
  The store's row from before the `install` that is running, or nil for a new
  store. Call it from a change in your `install` action.
  """
  @spec previous(Ash.Changeset.t()) :: Ash.Resource.Record.t() | nil
  def previous(changeset) do
    case Internal.fetch(changeset) do
      {:ok, internal} -> internal.previous
      :error -> nil
    end
  end
end
