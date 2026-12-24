{:ok, _} =
  Supervisor.start_link(
    [
      AshStoreroom.TestRepo,
      AshStoreroom.TestVault,
      {Oban, Application.fetch_env!(:ash_storeroom, Oban)},
      AshStoreroom.TestWeb.Endpoint
    ],
    strategy: :one_for_one
  )

Ecto.Adapters.SQL.Sandbox.mode(AshStoreroom.TestRepo, :manual)
ExUnit.start()
