defmodule AshStoreroom.Store.Changes.StoreTokens do
  @moduledoc false
  use Ash.Resource.Change

  import AshStoreroom.Store.Changes.Helpers

  @impl true
  def change(changeset, _opts, _context) do
    with_internal(changeset, &write_keys(changeset, &1.keys))
  end
end
