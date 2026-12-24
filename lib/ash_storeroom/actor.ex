defmodule AshStoreroom.Actor do
  @moduledoc """
  Who runs an action the library starts: a store, and the staff member who has
  the app open. `staff_id` is nil when nobody is there, as in a webhook or a
  job. `store_id` is nil when the store has no row, as in its first sign-in.

  It is also a scope: `Ash.read!(Product, scope: actor)` sets the actor and the
  store's tenant.

  Your policies compare a row with it:

      policy action_type([:read, :update]) do
        authorize_if expr(store_id == ^actor(:store_id))
      end
  """

  alias AshStoreroom.Store.Info

  @enforce_keys [:app, :shop_domain]
  defstruct [:app, :shop_domain, :store_id, :tenant, :staff_id]

  @type t :: %__MODULE__{
          app: module(),
          shop_domain: String.t(),
          store_id: term(),
          tenant: term(),
          staff_id: String.t() | nil
        }

  @doc false
  def new(app, shop, store, staff_id \\ nil) do
    %__MODULE__{
      app: app,
      shop_domain: shop,
      store_id: store && Info.id(store),
      tenant: store && Info.tenant(store),
      staff_id: staff_id
    }
  end

  defimpl Ash.Scope.ToOpts do
    def get_actor(actor), do: {:ok, actor}
    def get_tenant(%{tenant: nil}), do: :error
    def get_tenant(%{tenant: tenant}), do: {:ok, tenant}
    def get_context(_actor), do: :error
    def get_tracer(_actor), do: :error
    def get_authorize?(_actor), do: :error
  end
end
