defmodule AshStoreroom.App do
  @moduledoc """
  One Shopify app's settings. A server that runs two Shopify apps has two of
  these modules.

      defmodule MyApp.Storeroom do
        use AshStoreroom.App, otp_app: :my_app, store: MyApp.Shops.Store
      end

  `store` is the resource that uses `AshStoreroom.Store`.

  Set the app's credentials in `config/runtime.exs`:

      config :my_app, MyApp.Storeroom,
        client_id: System.fetch_env!("SHOPIFY_CLIENT_ID"),
        client_secret: System.fetch_env!("SHOPIFY_CLIENT_SECRET"),
        old_client_secret: System.get_env("SHOPIFY_OLD_CLIENT_SECRET"),
        api_version: "2026-10"

  ## Settings

    * `client_id`, `client_secret` - from the app's page in Shopify's Dev
      Dashboard
    * `old_client_secret` - set it while you change the client secret. The
      library accepts tokens and webhooks signed with either one. The log says
      each time the old one was used, so you can see when to remove it.
    * `api_version` - the Admin API version every call asks for
    * `oban` and `queue` - the Oban instance and the queue the library's jobs
      use. The defaults are `Oban` and `:default`.
    * `req_options` - extra options for `Req`. Tests pass
      `[plug: {Req.Test, MyApp.Storeroom}]`

  A client secret that is missing, blank or shorter than 16 bytes counts as no
  secret, and the library then refuses every token and every webhook.
  """

  alias AshStoreroom.Error
  alias AshStoreroom.Store.Info

  @min_secret 16
  @default_api_version "2026-10"

  defmodule Settings do
    @moduledoc false
    @derive {Inspect, only: [:app, :client_id, :api_version]}
    defstruct [
      :app,
      :client_id,
      :client_secret,
      :old_client_secret,
      :api_version,
      :oban,
      :queue,
      req_options: []
    ]
  end

  @type t :: module()

  @callback __storeroom__(:otp_app | :store) :: atom()

  defmacro __using__(opts) do
    # The store resource names this module too. Expanding the names as if inside
    # a function keeps the two from needing each other to compile.
    opts = Macro.expand_literals(opts, %{__CALLER__ | function: {:__storeroom__, 1}})
    otp_app = Keyword.fetch!(opts, :otp_app)
    store = opts[:store]

    quote do
      @behaviour AshStoreroom.App

      @impl AshStoreroom.App
      def __storeroom__(:otp_app), do: unquote(otp_app)
      def __storeroom__(:store), do: unquote(store)
    end
  end

  @doc false
  def store!(app) do
    store =
      app.__storeroom__(:store) ||
        raise ArgumentError, "add `store: MyApp.Shops.Store` to `use AshStoreroom.App`"

    case Info.storeroom_app(store) do
      {:ok, ^app} -> store
      _ -> raise ArgumentError, "#{inspect(store)} needs `storeroom do app #{inspect(app)} end`"
    end
  end

  @doc false
  # Finds the app a job's arguments name.
  def from_name!(name) do
    app = Module.safe_concat([name])

    if Code.ensure_loaded?(app) and function_exported?(app, :__storeroom__, 1),
      do: app,
      else: raise(ArgumentError, "#{name} does not use AshStoreroom.App")
  end

  @doc false
  def settings!(app) do
    otp_app = app.__storeroom__(:otp_app)

    case Application.get_env(otp_app, app, []) do
      [] ->
        raise ArgumentError, """
        #{inspect(app)} has no settings. Add them to config/runtime.exs:

            config #{inspect(otp_app)}, #{inspect(app)},
              client_id: "...",
              client_secret: "..."
        """

      settings ->
        %Settings{
          app: app,
          client_id: settings[:client_id],
          client_secret: secret(settings[:client_secret]),
          old_client_secret: secret(settings[:old_client_secret]),
          api_version: settings[:api_version] || @default_api_version,
          oban: settings[:oban] || Oban,
          queue: settings[:queue] || :default,
          req_options: settings[:req_options] || []
        }
    end
  end

  # A blank or short secret would let anyone sign a token or a webhook.
  defp secret(secret) when is_binary(secret) do
    # A secret read from a file often ends with a newline.
    secret = String.trim(secret)
    if byte_size(secret) >= @min_secret, do: secret
  end

  defp secret(_secret), do: nil

  @doc false
  # Runs `check` with the current client secret, then with the old one.
  # Returns whether either passed, or an error when the app has no secret.
  def verify_with_secrets(app, what, check) do
    case settings!(app) do
      %Settings{client_secret: nil} ->
        {:error, %Error{reason: :not_configured}}

      settings ->
        cond do
          check.(settings.client_secret) -> {:ok, true}
          settings.old_client_secret && check.(settings.old_client_secret) -> used_old(app, what)
          true -> {:ok, false}
        end
    end
  end

  defp used_old(app, what) do
    require Logger
    Logger.info("#{inspect(app)}: #{what} was signed with the old client secret")
    {:ok, true}
  end
end
