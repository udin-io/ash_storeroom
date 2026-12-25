# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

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
