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
