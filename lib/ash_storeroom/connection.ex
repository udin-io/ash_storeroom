defmodule AshStoreroom.Connection do
  @moduledoc """
  A store's address and its key, for one app. `inspect/1` leaves the key out.
  """

  @derive {Inspect, only: [:app, :shop]}
  @enforce_keys [:app, :shop, :access_token]
  defstruct [:app, :shop, :access_token]

  @type t :: %__MODULE__{app: module(), shop: String.t(), access_token: String.t()}

  @doc "Joins an app, a store's address and a key you hold for it."
  @spec new(AshStoreroom.App.t(), String.t(), String.t()) :: t()
  def new(app, shop, access_token) do
    %__MODULE__{app: app, shop: shop, access_token: access_token}
  end
end
