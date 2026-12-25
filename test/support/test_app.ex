defmodule AshStoreroom.TestApp do
  @moduledoc false
  # The Shopify app most tests run as. `AshStoreroom.Case` configures it.
  use AshStoreroom.App, otp_app: :ash_storeroom, store: AshStoreroom.TestShops.Store

  @secret "test-client-secret-5f1c0a9e"

  def secret, do: @secret

  @doc "The settings each test starts from. Requests go to `Req.Test`."
  def settings(app \\ __MODULE__) do
    [
      client_id: "test-client-id",
      client_secret: @secret,
      api_version: "2026-10",
      req_options: [plug: {Req.Test, app}]
    ]
  end
end

defmodule AshStoreroom.OtherTestApp do
  @moduledoc false
  # A second app on the same server.
  use AshStoreroom.App, otp_app: :ash_storeroom, store: AshStoreroom.TestShops.LegacyStore

  def settings do
    [
      client_id: "other-client-id",
      client_secret: "other-client-secret-77aa31",
      api_version: "2026-10",
      req_options: [plug: {Req.Test, __MODULE__}]
    ]
  end
end
