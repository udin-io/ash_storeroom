defmodule Example.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    Supervisor.start_link(
      [
        Example.Repo,
        Example.Vault,
        {Phoenix.PubSub, name: Example.PubSub},
        {Oban, Application.fetch_env!(:example, Oban)},
        ExampleWeb.Endpoint
      ],
      strategy: :one_for_one
    )
  end
end

defmodule Example.Repo do
  use AshPostgres.Repo, otp_app: :example

  @impl true
  def installed_extensions, do: ["ash-functions"]

  @impl true
  def min_pg_version, do: %Version{major: 15, minor: 0, patch: 0}
end

defmodule Example.Vault do
  use Cloak.Vault, otp_app: :example

  # A real app reads its key from the environment.
  @impl true
  def init(config) do
    key = :crypto.hash(:sha256, "only-for-this-example")
    cipher = {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V1", key: key, iv_length: 12}
    {:ok, Keyword.put(config, :ciphers, default: cipher)}
  end
end
