defmodule AshStoreroom do
  @moduledoc """
  Signs a Shopify store in to an Ash app, keeps the store's keys and calls its
  Admin API.

  An app describes itself once, in a module that uses `AshStoreroom.App`.
  """

  alias AshStoreroom.{Client, Connection, Error, Tokens}
  alias AshStoreroom.Store.Info
  alias AshStoreroom.Workers.KeepAlive

  @type store :: Ash.Resource.Record.t() | Connection.t()

  @doc """
  Signs a store in. `id_token` is the token App Bridge gave the page, and it
  names the store.

      AshStoreroom.install(MyApp.Storeroom, id_token, %{plan: "free"})
      # => {:ok, %MyApp.Shops.Store{shop_domain: "shoes.myshopify.com"}}

  A store whose keys still work comes back as it is, with no call to Shopify
  and no use of `input`. Otherwise the library trades the token for new keys
  and runs the resource's `install` action with `input`.

  ## Options

    * `:actor` - who runs the action. The default is an `AshStoreroom.Actor`
      with the store and the staff member.
    * `:tenant`, `:context` - passed to the action
  """
  @spec install(AshStoreroom.App.t(), String.t(), map(), keyword()) ::
          {:ok, Ash.Resource.Record.t()} | {:error, Error.t() | Ash.Error.t()}
  def install(app, id_token, input \\ %{}, opts \\ []),
    do: Tokens.install(app, id_token, input, opts)

  @doc """
  Saves keys from a sign-in of your own, such as Shopify's authorization code
  grant. The library does not check who signed in, so call this only after
  you have.

  `fetch_keys` asks Shopify for the keys and returns `{:ok, body}` with the
  token endpoint's answer. It runs under the store's lock, because Shopify
  ends a store's older refresh tokens on each sign-in. Keep it under 10
  seconds. The answer must hold both keys, so ask for them with `expiring: 1`.

      AshStoreroom.store_tokens(MyApp.Storeroom, shop, fn ->
        MyApp.ShopifyOAuth.exchange_code(shop, code)
      end)

  It runs the resource's `install` action, so it also creates a new store.
  `input` and `opts` are those of `install/4`.
  """
  @spec store_tokens(
          AshStoreroom.App.t(),
          String.t(),
          (-> {:ok, map()} | {:error, term()}),
          map(),
          keyword()
        ) :: {:ok, Ash.Resource.Record.t()} | {:error, term()}
  def store_tokens(app, shop, fetch_keys, input \\ %{}, opts \\ []),
    do: Tokens.store_tokens(app, shop, fetch_keys, input, opts)

  @doc """
  Marks a store as uninstalled and clears its keys. The library does this
  itself when Shopify says the store removed the app.

  `at` is when it happened. The library changes nothing when the store signed
  in after that.
  """
  @spec uninstall(AshStoreroom.App.t(), String.t(), DateTime.t()) ::
          {:ok, Ash.Resource.Record.t()} | {:error, term()}
  def uninstall(app, shop, at \\ DateTime.utc_now()), do: Tokens.uninstall(app, shop, at)

  @doc """
  Reads a store that has the app, by its address. The keys are not loaded.
  """
  @spec fetch_store(AshStoreroom.App.t(), String.t()) ::
          {:ok, Ash.Resource.Record.t()} | {:error, Error.t()}
  def fetch_store(app, shop), do: Tokens.fetch_installed(app, shop)

  @doc """
  Starts a job for each installed store that renews its keys now. Use it after
  you change the client secret: a key stops working when you revoke the secret
  that fetched it.
  """
  @spec renew_all(AshStoreroom.App.t()) :: :ok
  def renew_all(app), do: KeepAlive.renew_all(app)

  @doc """
  Runs a GraphQL document against the store's Admin API and returns its data.

      AshStoreroom.query(store, "query { shop { name } }")
      # => {:ok, %{"shop" => %{"name" => "Shoes"}}}

  `store` is a row of your store resource. The library reads the key from the
  database for each call, and renews it first when it has less than 5 minutes
  left. When Shopify refuses the key of a query, the library renews it and
  asks once more. It never repeats a mutation. Renewing a key can add 10
  seconds.

  An answer that holds errors is an error, even when it also holds data.

  When Shopify says the store's cost limit is spent, the call waits until
  enough points are back for this query and tries again.

  ## Options

    * `:variables` - the document's variables
    * `:throttle` - `:wait` (the default), or `:fail_fast` to return the
      `:throttled` error at once. Use `:fail_fast` in a LiveView, where a wait
      would freeze the page.
    * `:max_wait` - the longest the whole call may take, in milliseconds, with
      its waits and its requests. The default is 60,000. Opening a connection
      can add 5 seconds.
  """
  @spec query(store(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def query(store, query, opts \\ [])
  def query(%Connection{} = connection, query, opts), do: Client.query(connection, query, opts)

  def query(%resource{shop_domain: shop}, query, opts) do
    app = Info.storeroom_app!(resource)

    with {:ok, key} <- Tokens.fresh(app, shop),
         {:error, %Error{reason: :unauthorized}} = refused <-
           query(Connection.new(app, shop, key), query, opts),
         {:ok, key} <- Tokens.replace(app, shop, key) do
      if read?(query), do: query(Connection.new(app, shop, key), query, opts), else: refused
    end
  end

  # A document that so much as names a mutation counts as one.
  defp read?(query), do: not String.contains?(query, "mutation")

  @doc """
  Reads every page of a list. `path` leads from the answer's data to the list,
  and `fun` gets each page's nodes and returns `{:ok, items}` or an error. The
  items of all pages come back as one list.

      query = \"\"\"
      query($cursor: String) {
        products(first: 100, after: $cursor) {
          nodes { id }
          pageInfo { hasNextPage endCursor }
        }
      }
      \"\"\"

      AshStoreroom.each_page(store, query, ["products"], fn nodes ->
        {:ok, Enum.map(nodes, & &1["id"])}
      end)

  The library sets the `cursor` variable. A page that does not say whether it
  is the last returns the `:bad_response` error, never a part of the list. The
  options are those of `query/3`, and `:max_wait` counts for each page.
  """
  @spec each_page(
          store(),
          String.t(),
          [String.t()],
          ([map()] -> {:ok, list()} | {:error, term()}),
          keyword()
        ) :: {:ok, list()} | {:error, term()}
  def each_page(store, query, path, fun, opts \\ []),
    do: Client.each_page(store, query, path, fun, opts)
end
