defmodule AshStoreroom.Checks.Internal do
  @moduledoc """
  A policy check that passes only for calls the library makes.

  The library adds it to its own actions (`install`, `store_tokens`,
  `uninstall`, `require_reopen` and `storeroom_read`), and refuses those
  actions to everyone else. Use it in your own policy when only a webhook or
  the library may run your action:

      policy action(:sync_product) do
        authorize_if AshStoreroom.Checks.Internal
      end
  """

  use Ash.Policy.SimpleCheck

  alias AshStoreroom.Store.Internal

  @impl true
  def describe(_opts), do: "called by AshStoreroom"

  @impl true
  def match?(_actor, %{subject: subject}, _opts), do: match?({:ok, _}, Internal.fetch(subject))
  def match?(_actor, _context, _opts), do: false
end
