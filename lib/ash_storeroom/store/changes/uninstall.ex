defmodule AshStoreroom.Store.Changes.Uninstall do
  @moduledoc false
  use Ash.Resource.Change

  import AshStoreroom.Store.Changes.Helpers

  alias AshStoreroom.Store.Info

  @impl true
  def change(changeset, _opts, _context) do
    with_internal(changeset, fn internal ->
      changeset
      |> Ash.Changeset.force_change_attributes(%{
        status: Info.storeroom_uninstalled_status!(changeset.resource),
        uninstalled_at: internal.at,
        needs_reopen_at: nil
      })
      # A table that does not allow an empty key keeps the old one. Shopify has
      # already ended it, and `status` stops the library from using it.
      |> clear([
        :encrypted_access_token,
        :encrypted_refresh_token,
        :access_token_expires_at,
        :refresh_token_expires_at
      ])
      |> emit(:store_uninstalled, %{app: internal.app, shop_domain: internal.shop_domain})
    end)
  end
end
