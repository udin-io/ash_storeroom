defmodule AshStoreroom.StoreCase do
  @moduledoc false
  # For tests that keep stores in the database.
  use ExUnit.CaseTemplate

  alias AshPostgres.DataLayer.Info
  alias AshStoreroom.{TestApp, TestRepo}
  alias AshStoreroom.TestShops.Note
  alias Ecto.Adapters.SQL.Sandbox

  @shop "shoes.myshopify.com"

  using do
    quote do
      use AshStoreroom.Case, async: false
      use Oban.Testing, repo: AshStoreroom.TestRepo

      import AshStoreroom.StoreCase

      alias AshStoreroom.{Error, TestRepo, Tokens}
      alias AshStoreroom.TestShops.{LegacyStore, Note, Store}

      @moduletag :capture_log
      @shop unquote(@shop)
    end
  end

  setup tags do
    unless tags[:real_connections] do
      pid = Sandbox.start_owner!(TestRepo, shared: true)
      on_exit(fn -> Sandbox.stop_owner(pid) end)
    end

    :ok
  end

  @doc "The answer of Shopify's token endpoint, per the \"Access tokens\" page."
  def keys_answer(name, changes \\ %{}) do
    Map.merge(
      %{
        "access_token" => "shpat_access_of_#{name}",
        "scope" => "read_products",
        "expires_in" => 3600,
        "refresh_token" => "shprt_refresh_of_#{name}",
        "refresh_token_expires_in" => 7_776_000
      },
      changes
    )
  end

  @doc """
  Answers Shopify's token endpoint with `keys`, a name or a function, and the
  Admin API with the store's name. Each request is told to the test.
  """
  def shopify(keys, api \\ &shop_answer/1, app \\ TestApp) do
    test = self()

    Req.Test.stub(app, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      if conn.request_path == "/admin/oauth/access_token" do
        params = URI.decode_query(body)
        send(test, {:token_request, conn.host, params})
        answer_keys(keys, conn, params)
      else
        [key] = Plug.Conn.get_req_header(conn, "x-shopify-access-token")
        send(test, {:api_request, conn.host, key})
        api.(conn)
      end
    end)
  end

  defp answer_keys(keys, conn, params) when is_function(keys), do: keys.(conn, params)
  defp answer_keys(name, conn, _params), do: Req.Test.json(conn, keys_answer(name))

  def shop_answer(conn), do: Req.Test.json(conn, %{"data" => %{"shop" => %{"name" => "Shoes"}}})

  def dead_refresh_token(conn, _params) do
    conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => "invalid_request"})
  end

  @doc "Signs a store in with keys called `name`."
  def install!(name, opts \\ []) do
    app = Keyword.get(opts, :app, TestApp)
    shop = Keyword.get(opts, :shop, @shop)
    shopify(name, &shop_answer/1, app)

    {:ok, store} =
      AshStoreroom.install(app, AshStoreroom.Test.id_token(app, shop), opts[:input] || %{})

    flush()
    store
  end

  @doc "Drops the messages `shopify/3` sent so far."
  def flush do
    receive do
      message when elem(message, 0) in [:token_request, :api_request] -> flush()
    after
      0 -> :ok
    end
  end

  @doc "Writes columns straight to the store's row."
  def set(%resource{shop_domain: shop} = store, columns) do
    import Ecto.Query
    query = from(s in Info.table(resource), where: s.shop_domain == ^shop)
    {1, _} = TestRepo.update_all(query, set: columns)
    store
  end

  def from_now(amount, unit \\ :second), do: DateTime.add(DateTime.utc_now(), amount, unit)

  @doc "The store's row with its keys, read as the library reads it."
  def row(app \\ TestApp, shop \\ @shop) do
    {:ok, store} =
      AshStoreroom.Tokens.fetch(app, shop, load: [:access_token, :refresh_token])

    store
  end

  @doc "What the signals wrote, oldest first."
  def notes,
    do:
      Note
      |> Ash.read!(authorize?: false)
      |> Enum.sort_by(& &1.inserted_at, DateTime)
      |> Enum.map(& &1.text)
end
