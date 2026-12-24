defmodule AshStoreroom.Store.Internal do
  @moduledoc false
  # What the library hands to its own actions, in the action's private context.
  # An action's inputs end up in errors and logs; this does not. Its presence
  # also marks the call as the library's (`AshStoreroom.Checks.Internal`).

  @derive {Inspect, only: []}
  defstruct [:app, :shop_domain, :keys, :at, :previous, :job]

  def context(fields), do: %{private: %{ash_storeroom: struct!(__MODULE__, fields)}}

  def fetch(%{context: %{private: %{ash_storeroom: %__MODULE__{} = internal}}}),
    do: {:ok, internal}

  def fetch(_subject), do: :error
end
