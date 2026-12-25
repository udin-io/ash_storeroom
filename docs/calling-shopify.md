# Calling Shopify

`AshStoreroom.query/3` runs one GraphQL document against a store's Admin API.

```elixir
AshStoreroom.query(store, "query { shop { name } }")
# => {:ok, %{"shop" => %{"name" => "Shoes"}}}
```

`store` is a row of your store resource, as in
[Signing stores in](stores.md). With a key of your own, use
`AshStoreroom.Connection.new/3` instead.

The library checks the store's address before every call and sends nothing to
an address outside `myshopify.com`. It follows no redirect, because a redirect
could take the store's key to another host.

## When Shopify throttles a call

Shopify gives each store a number of points, and each query costs some. When
the points are spent, the library works out how long the store needs to get
back what your query costs, waits that long and tries again. One call takes 60
seconds at most, and `max_wait` changes that.

A LiveView cannot wait: the page would freeze. Ask for the error instead:

```elixir
AshStoreroom.query(store, query, throttle: :fail_fast)
# => {:error, %AshStoreroom.Error{reason: :throttled}}
```

## As the staff member

`as_staff: {actor, id_token}` makes a call with the person's own key, so Shopify
refuses what they may not do in the store.
[Pages inside the Shopify admin](embedded-pages.md) shows how the token reaches
your event.

```elixir
AshStoreroom.query(store, query, as_staff: {actor, id_token})
# => {:error, %AshStoreroom.Error{reason: :forbidden, codes: ["ACCESS_DENIED"]}}
```

- The ID token must name the actor's own store and staff member, and so must the
  key Shopify gives for it. Anything else is `:invalid_token`, `:expired_token`
  or `:bad_response`.
- The library never uses the store's key instead, whatever fails.
- It keeps the person's key for one call only. Two calls in one event trade the
  token twice, and each trade is one more request to Shopify, 10 seconds at most.
  Put what belongs together in one GraphQL document.
- A throttled call waits until the ID token ends, a minute at most.
- Shopify limits the person's key to your app's own access scopes too. A missing
  scope of the app is also `:forbidden`.

## Reading a long list

`AshStoreroom.each_page/5` reads every page and calls your function with each
one. Your query takes a `$cursor` variable and asks for `pageInfo`.

```elixir
query = """
query($cursor: String) {
  products(first: 100, after: $cursor) {
    nodes { id }
    pageInfo { hasNextPage endCursor }
  }
}
"""

AshStoreroom.each_page(store, query, ["products"], fn nodes ->
  {:ok, Enum.map(nodes, & &1["id"])}
end)
```

You get the whole list or an error, never a part of the list. That matters
when you delete the rows Shopify no longer lists.

With `:as_staff`, each page trades the ID token again, so the walk must end
within the token's minute.

## The API version

The library asks for the version in your settings. Shopify drops each version
after about a year and then answers with a newer one, without an error. The
library writes one warning to the log when that happens.

## Changing the client secret

1. Make a new secret in Shopify's Dev Dashboard.
2. Set `client_secret` to the new one and `old_client_secret` to the old one,
   and deploy. The library accepts both and sends Shopify only the new
   one.
3. Call `AshStoreroom.renew_all(MyApp.Storeroom)` and wait for its jobs. A key
   belongs to the client secret that fetched it, and stops working when you
   revoke that secret.
4. Revoke the old secret in Shopify.
5. Watch the log. A line says each time something was signed with the old
   secret. Shopify signs webhooks with the old one until you revoke it, and
   for up to an hour after. When the lines stop, remove `old_client_secret`.

## Tests

Answer the library's calls with `Req.Test`:

```elixir
# config/test.exs
config :my_app, MyApp.Storeroom,
  client_id: "test-client-id",
  client_secret: "a-client-secret-for-tests",
  req_options: [plug: {Req.Test, MyApp.Storeroom}]
```

```elixir
Req.Test.stub(MyApp.Storeroom, fn conn ->
  Req.Test.json(conn, %{"data" => %{"shop" => %{"name" => "Shoes"}}})
end)
```

`AshStoreroom.Test` makes ID tokens and webhook signatures for your tests.
