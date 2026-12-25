# Pages inside the Shopify admin

Your pages open in a frame inside the Shopify admin, where browsers drop your
cookies. So Shopify signs people in with a short ID token. The library checks
it on every page load and every live connection.

## Set it up

**1. Keep the token out of your log**, in `config/config.exs`:

```elixir
config :phoenix, :filter_parameters, ["password", "id_token"]
```

The plug raises until you do. The token lives one minute. It is also in the
address of the first page load and of each live connection, so a proxy that logs
whole addresses logs it too.

**2. Route your pages** through the plug and the hook:

```elixir
pipeline :embedded do
  plug :accepts, ["html"]
  plug :put_root_layout, html: {MyAppWeb.Layouts, :embedded}
  plug :put_secure_browser_headers
  plug AshStoreroom.Plug, app: MyApp.Storeroom
end

scope "/", MyAppWeb do
  pipe_through :embedded

  live_session :embedded,
    on_mount: {AshStoreroom.Live, MyApp.Storeroom},
    session: {AshStoreroom.Live, :session, []} do
    live "/", HomeLive
  end
end
```

**3. Load App Bridge** first in the layout's `<head>`:

```heex
<AshStoreroom.Components.app_bridge app={MyApp.Storeroom} />
<script defer src={~p"/assets/js/app.js"}></script>
```

**4. Start the socket with the library's JavaScript**, in `assets/js/app.js`:

```js
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {start, params, hooks} from "ash_storeroom"

const liveSocket = new LiveSocket("/live", Socket, {params, hooks})
start(liveSocket)
```

Do not call `liveSocket.connect()`. `start` does, once it has a token. Phoenix's
esbuild setup finds the package in `deps`.

## In a LiveView

```elixir
def handle_event("rename", %{"id" => id, "title" => title}, socket) do
  actor = socket.assigns.current_actor
  product = Ash.get!(MyApp.Catalog.Product, id, scope: actor)
  Ash.update!(product, %{title: title}, scope: actor)
  {:noreply, socket}
end
```

`scope: actor` sets the actor and the store's tenant. The library reads the
store again before each event and each message to the page, so an open page
stops once the store removes the app. These places need your care:

- An event or a `start_async` result of a LiveComponent does not reach the
  hook. Pass `current_actor` to the component and call
  `AshStoreroom.Live.check/1` first.
- An upload's callbacks do not reach it. Call `check/1` there too.
- `assign_async` and `stream_async` do not reach it. Use `start_async` in the
  LiveView.

When the database does not answer, an open page stays open and refuses events.
A page that must connect again meanwhile shows a line that says to try later.

Any staff member of the store can open the app. `@current_actor.staff_id` says
who it is, and Shopify's token does not say what they may do.

## Links and the save bar

An `s-link` or `s-button` with an `href`, and the admin's own menu, change pages
in place. Use `<.link navigate>` for your own links. All of these ask first when
the save bar shows. A plain `<a href>` loads a page with no token, which then
needs one more load.

`AshStoreroom.Components.save_bar/1` shows Shopify's save bar and explains the
form. Give the form a `phx-change` event. Without one, LiveView puts a
field back that someone changes while a save is on its way. The server then
holds unsaved values, so give the bar an `on_discard` event that drops them.

Call `confirmLeave()` from the library's JavaScript before you move a person
away yourself. It asks about unsaved changes.

Each change of Shopify's own fields, such as `s-text-field` and `s-choice-list`,
runs their form's `phx-change`. The save bar does not follow `s-choice-list`
yet, so save its choice from the event.

## A request from your own JavaScript

App Bridge adds the ID token to each `fetch` as `authorization: Bearer ...`.
Check it with `AshStoreroom.IdToken.verify/2`, and read the store with
`AshStoreroom.fetch_store/2`:

```elixir
with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
     {:ok, %{shop: shop}} <- AshStoreroom.IdToken.verify(MyApp.Storeroom, token),
     {:ok, store} <- AshStoreroom.fetch_store(MyApp.Storeroom, shop) do
```

## Test it

The first load asks Shopify for the store's keys, so answer that call:

```elixir
Req.Test.stub(MyApp.Storeroom, fn conn ->
  Req.Test.json(conn, %{
    "access_token" => "test-access-token",
    "expires_in" => 3600,
    "refresh_token" => "test-refresh-token",
    "refresh_token_expires_in" => 7_776_000
  })
end)

token = AshStoreroom.Test.id_token(MyApp.Storeroom, "shoes.myshopify.com")

{:ok, view, html} =
  conn
  |> get("/", %{"id_token" => token})
  |> put_connect_params(%{"id_token" => token})
  |> live()
```

`example/` in the library's repository is a small app with a stand-in for the
Shopify admin. Its browser test runs this whole path.
