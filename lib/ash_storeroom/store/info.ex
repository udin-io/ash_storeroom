defmodule AshStoreroom.Store.Info do
  @moduledoc "Reads the `storeroom` section of a resource."

  use Spark.InfoGenerator, extension: AshStoreroom.Store, sections: [:storeroom]

  alias Ash.Resource.Info, as: ResourceInfo

  @doc "Whether the store has the app installed."
  @spec installed?(Ash.Resource.Record.t()) :: boolean()
  def installed?(%resource{status: status}), do: status in storeroom_installed_statuses!(resource)

  @doc "The tenant of the store's other rows."
  @spec tenant(Ash.Resource.Record.t()) :: term()
  def tenant(%resource{} = store) do
    case storeroom_tenant_attribute(resource) do
      {:ok, name} -> Map.fetch!(store, name)
      :error -> id(store)
    end
  end

  @doc "The store's primary key."
  @spec id(Ash.Resource.Record.t()) :: term()
  def id(%resource{} = store) do
    [key] = ResourceInfo.primary_key(resource)
    Map.fetch!(store, key)
  end
end
