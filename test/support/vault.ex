defmodule AshStoreroom.TestVault do
  @moduledoc false
  use Cloak.Vault, otp_app: :ash_storeroom

  @impl GenServer
  def init(_config) do
    key = :crypto.hash(:sha256, "a key for tests only")
    {:ok, [ciphers: [default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V1", key: key}]]}
  end
end
