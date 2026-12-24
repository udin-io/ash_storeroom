defmodule AshStoreroom.Signals do
  @moduledoc """
  What the library tells your resources about a store. Listen with
  `Ash.Signals`:

      signals_in do
        from AshStoreroom.Signals do
          on :store_uninstalled, :stop_syncing
        end
      end

  A listener runs in the same transaction as the change, while the library
  holds the store's lock. When it fails, the change is rolled back. A listener
  that calls another service must use a delivery that starts a job.

  A server that runs two Shopify apps gets both apps' signals, so read `app`.

    * `store_installed` - a store that was not installed now is. `reinstalled`
      is true when the store had the app before.
    * `store_uninstalled` - the store removed the app.
  """

  use Ash.Signals

  signals do
    signal :store_installed do
      argument :app, :atom, allow_nil?: false
      argument :shop_domain, :string, allow_nil?: false
      argument :reinstalled, :boolean, allow_nil?: false
    end

    signal :store_uninstalled do
      argument :app, :atom, allow_nil?: false
      argument :shop_domain, :string, allow_nil?: false
    end
  end
end
