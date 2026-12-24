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
