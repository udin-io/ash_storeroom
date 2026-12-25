defmodule AshStoreroom.TestRepo do
  @moduledoc false
  use AshPostgres.Repo, otp_app: :ash_storeroom

  @impl true
  def installed_extensions, do: ["ash-functions"]

  @impl true
  def min_pg_version, do: %Version{major: 15, minor: 0, patch: 0}
end

defmodule AshStoreroom.TestReplica do
  @moduledoc false
  # Stands in for a replica. See `AshStoreroom.TestShops.LegacyStore.repo/2`.
  use AshPostgres.Repo, otp_app: :ash_storeroom

  @impl true
  def installed_extensions, do: AshStoreroom.TestRepo.installed_extensions()

  @impl true
  def min_pg_version, do: AshStoreroom.TestRepo.min_pg_version()
end
