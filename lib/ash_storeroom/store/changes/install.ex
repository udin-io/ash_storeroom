defmodule AshStoreroom.Store.Changes.Install do
  @moduledoc false
  use Ash.Resource.Change

  import AshStoreroom.Store.Changes.Helpers

  alias AshStoreroom.Store.Info

  @impl true
  def change(changeset, _opts, _context) do
    with_internal(changeset, fn internal ->
      previous = internal.previous
      installed? = previous != nil and Info.installed?(previous)

      status =
        if installed?,
          do: previous.status,
          else: hd(Info.storeroom_installed_statuses!(changeset.resource))

      changeset =
        changeset
        |> Ash.Changeset.force_change_attributes(%{
          shop_domain: internal.shop_domain,
          status: status,
          installed_at: if(installed?, do: previous.installed_at) || internal.at,
          signed_in_at: internal.at,
          uninstalled_at: nil
        })
        |> write_keys(internal.keys)

      if installed? do
        changeset
      else
        emit(changeset, :store_installed, %{
          app: internal.app,
          shop_domain: internal.shop_domain,
          reinstalled: previous != nil
        })
      end
    end)
  end
end
