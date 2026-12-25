defmodule AshStoreroom do
  @moduledoc """
  Calls a Shopify store's Admin API for an Ash app.

  An app describes itself once, in a module that uses `AshStoreroom.App`.
  """

  alias AshStoreroom.{Client, Connection, Error}

  @doc """
  Runs a GraphQL document against the store's Admin API and returns its data.

      AshStoreroom.query(store, "query { shop { name } }")
      # => {:ok, %{"shop" => %{"name" => "Shoes"}}}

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
  @spec query(Connection.t(), String.t(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def query(store, query, opts \\ [])
  def query(%Connection{} = connection, query, opts), do: Client.query(connection, query, opts)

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
          Connection.t(),
          String.t(),
          [String.t()],
          ([map()] -> {:ok, list()} | {:error, term()}),
          keyword()
        ) :: {:ok, list()} | {:error, term()}
  def each_page(store, query, path, fun, opts \\ []),
    do: Client.each_page(store, query, path, fun, opts)
end
