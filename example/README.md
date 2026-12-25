# Example app

A small app that uses AshStoreroom: two pages with a form and Shopify's
save bar, one page with a list, one that works on an order as the staff member,
and the webhooks.

## With the stand-in

You need Postgres on `localhost:5432` with the user and password `postgres`.

    mix setup
    mix run --no-halt

Open http://localhost:4000/admin. The page around the app stands in for the
Shopify admin, and nothing calls Shopify.

## Its browser test

    npm install
    npx playwright install chromium
    mix test

## In a real store

1. Start a tunnel to port 4000, for example `cloudflared tunnel --url
   http://localhost:4000`, and copy its `https://` address.
2. In Shopify's Dev Dashboard, create an app. Set its URL to that address,
   leave **Embed app in Shopify admin** on, and release the version.
3. Install the app in a development store.
4. Start the example with the app's credentials:

        SHOPIFY_CLIENT_ID=... SHOPIFY_CLIENT_SECRET=... APP_URL=https://... mix run --no-halt

5. Open the app in the store's admin, change the greeting and press Save.
