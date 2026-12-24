defmodule AshStoreroom.Webhooks.Route do
  @moduledoc false
  # One `on` or `privacy` line.
  defstruct [
    :topic,
    :resource,
    :action,
    :transform,
    :privacy?,
    :__identifier__,
    :__spark_metadata__,
    fields: []
  ]
end
