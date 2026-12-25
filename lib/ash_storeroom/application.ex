defmodule AshStoreroom.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    _ = :logger.add_primary_filter(:ash_storeroom, {&AshStoreroom.LogFilter.hide/2, []})
    Supervisor.start_link([], strategy: :one_for_one)
  end

  @impl true
  def stop(_state), do: :logger.remove_primary_filter(:ash_storeroom)
end
