defmodule AshStoreroom.Plug do
  @moduledoc """
  Signs a store in when a page opens inside the Shopify admin. Put it in the
  pipeline of your embedded pages:

      pipeline :embedded do
        plug :accepts, ["html"]
        plug :put_root_layout, html: {MyAppWeb.Layouts, :embedded}
        plug :put_secure_browser_headers
        plug AshStoreroom.Plug, app: MyApp.Storeroom
      end

  Shopify adds an `id_token` to the address of the first page load. The plug
  checks it, runs `AshStoreroom.install/4`, and assigns:

    * `:current_store` - the store's row, without its keys
    * `:current_actor` - an `AshStoreroom.Actor`
    * `:current_tenant` - the store's tenant

  It also sets Ash's actor and tenant for `Ash.PlugHelpers`.

  The store comes only from the token, never from the `shop` in the address. A
  page with no valid token shows no data. It gets the status 401 and a line
  that says to open the app from Shopify. The library's JavaScript finds that
  page, asks Shopify for a token and loads the page again. When the token is
  fine and Shopify or the database does not answer, the page gets 503 and says
  to try again.

  Only the store and Shopify's admin may show a page in a frame
  (`AshStoreroom.Frame`).

  ## Options

    * `:app` - your `AshStoreroom.App` module
    * `:input` - the input of your `install` action, as a map or as
      `{module, function, args}`, which the plug calls with the conn first
    * `:refused` - `{module, template}` for a refused page of your own. Put
      `AshStoreroom.Components.needs_token/1` in it. It gets the assign
      `@try_again?`, which is true for a 503.

  ## Keep the token out of your log

  Phoenix logs a page's parameters. The plug raises until the token is
  filtered:

      config :phoenix, :filter_parameters, ["password", "id_token"]

  That does not cover the report of a page that crashes while it connects. The
  library hides the token there by itself, with a filter on Erlang's logger.
  """

  @behaviour Plug

  import Plug.Conn

  alias AshStoreroom.{Actor, Error, Frame, IdToken}
  alias AshStoreroom.Store.Info

  require Logger

  # The rest of the reasons are not about the token.
  @token_reasons [:invalid_token, :expired_token, :invalid_shop]

  @impl Plug
  def init(opts) do
    opts =
      Keyword.validate!(opts, [:app, input: %{}, refused: {AshStoreroom.Components, :refused}])

    %{app: Keyword.fetch!(opts, :app), input: opts[:input], refused: opts[:refused]}
  end

  @impl Plug
  def call(conn, opts) do
    check_filter!()
    conn = fetch_query_params(conn)

    case sign_in(conn, opts) do
      {:ok, store, staff_id} ->
        conn |> Frame.put(store.shop_domain) |> assign_store(opts.app, store, staff_id)

      {:error, error} ->
        refuse(conn, opts, error)
    end
  end

  defp sign_in(conn, %{app: app} = opts) do
    id_token = conn.query_params["id_token"]

    with {:ok, %IdToken{staff_id: staff_id}} <- IdToken.verify(app, id_token),
         {:ok, store} <- AshStoreroom.install(app, id_token, input(opts.input, conn)) do
      {:ok, store, staff_id}
    end
  end

  defp input({module, function, args}, conn), do: apply(module, function, [conn | args])
  defp input(input, _conn), do: input

  defp assign_store(conn, app, store, staff_id) do
    actor = Actor.new(app, store.shop_domain, store, staff_id)
    tenant = Info.tenant(store)

    conn
    |> assign(:current_store, store)
    |> assign(:current_actor, actor)
    |> assign(:current_tenant, tenant)
    |> Ash.PlugHelpers.set_actor(actor)
    |> Ash.PlugHelpers.set_tenant(tenant)
  end

  # The address may name who frames this page, because the page holds no data.
  defp refuse(conn, opts, error) do
    {view, template} = opts.refused
    status = status(error)

    conn
    |> Frame.put(conn.query_params["shop"])
    |> put_resp_header("cache-control", "no-store")
    |> put_status(status)
    |> Phoenix.Controller.put_view(html: view)
    |> Phoenix.Controller.put_layout(false)
    |> Phoenix.Controller.render(template,
      page_title: "This page did not open",
      try_again?: status == 503
    )
    |> halt()
  end

  defp status(%Error{reason: reason}) when reason in @token_reasons do
    Logger.info("A page was refused: #{reason}")
    401
  end

  defp status(%Error{} = error) do
    Logger.error("A store could not sign in: #{Exception.message(error)}")
    503
  end

  # The app's own part of `install` failed. The message can quote its input.
  defp status(error) do
    Logger.error("A store could not sign in: #{AshStoreroom.Failure.describe(error)}")
    503
  end

  # Phoenix keeps its filter in a form of its own once it has started, so this
  # asks Phoenix's logger what it would write. LiveView logs the page's whole
  # address too.
  defp check_filter! do
    logged =
      Phoenix.Logger.filter_values(%{
        "id_token" => "token",
        "url" => "https://a.b/?id_token=token"
      })

    if inspect(logged) =~ "=token" or logged["id_token"] == "token" do
      raise ArgumentError, """
      Phoenix would write each store's ID token to your log. Add it to config/config.exs:

          config :phoenix, :filter_parameters, ["password", "id_token"]
      """
    end
  end
end
