# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

### Fixed

- `AshStoreroom.Webhooks.Plug` takes only a body that starts with `{`, as
  Shopify's "Verify webhook deliveries" page asks. One with a space before it
  gets 401.

## 0.1.0-rc.0 - 2026-12-25

The first release candidate.

### Added

- `AshStoreroom.App` holds one Shopify app's settings, and an old client
  secret while you change it.
- `AshStoreroom.query/3` and `AshStoreroom.each_page/5` call a store's Admin
  API and wait when Shopify throttles the call.
- `AshStoreroom.IdToken` checks the token App Bridge gives an embedded page.
- `AshStoreroom.Hmac` checks a webhook's signature.
- `AshStoreroom.Test` makes tokens and signatures for an app's tests.
- `AshStoreroom.Store` adds a store's keys, statuses and private actions to
  your resource, and refuses to compile when a key is not encrypted.
- `AshStoreroom.install/4` signs a store in with an ID token, and
  `AshStoreroom.store_tokens/5` saves keys from a sign-in of your own.
- The library renews a store's keys before they end, one process at a time.
  `AshStoreroom.Workers.KeepAlive` does it daily for idle stores, and
  `AshStoreroom.renew_all/1` for all of them.
- `AshStoreroom.Signals` tells your resources when a store installs or removes
  the app.
- `AshStoreroom.Webhooks` lists each webhook topic with the Ash action it
  runs, and does not compile without Shopify's three privacy topics.
  `AshStoreroom.Webhooks.Plug` checks and saves each webhook once.
- `AshStoreroom.Plug` and `AshStoreroom.Live` sign a page inside the Shopify
  admin in to one store, on each load and each live connection, and close it
  once the store removes the app.
- `AshStoreroom.Frame` lets only the store and Shopify's admin frame a page.
- `AshStoreroom.Components` and `assets/js/ash_storeroom.js` bring App Bridge,
  the admin's menu and Shopify's save bar to a LiveView.
- `AshStoreroom.query/3` takes `:as_staff`, to make a call with the staff
  member's own Shopify rights. `data-ash-storeroom-as-staff` on a button or a
  form brings the fresh ID token it needs.
- `example/` shows a whole app, with a stand-in for the Shopify admin.
- A field of Shopify's own components, such as `s-choice-list`, runs its form's
  `phx-change`, and a choice that joins an open page keeps its value.

### Fixed

- A store whose renewal key Shopify refuses as `invalid_grant` asks to open the
  app again. The library knew only the name `invalid_request`.
