defmodule AshStoreroom.Store.Changes.RequireReopen do
  @moduledoc false
  # Keeps the dead keys, and stops their use until the next sign-in.
  use Ash.Resource.Change

  import AshStoreroom.Store.Changes.Helpers

  @impl true
  def change(changeset, _opts, _context) do
    with_internal(changeset, fn internal ->
      Ash.Changeset.force_change_attribute(changeset, :needs_reopen_at, internal.at)
    end)
  end
end
