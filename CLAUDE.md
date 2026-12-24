# ash_storeroom

A library for Shopify apps built on Ash. The repository is private today and
may become public, so write every file, commit message, issue and PR as if it
were public.

- Name no customer, no app that uses the library and no path from a
  developer's machine.
- No real store, key, secret or token goes in. Tests make their own.
- A store's key never reaches a log line, an error, an `inspect` or a job's
  arguments. Each place that handles a key has a test for it.
- No test calls Shopify. `Req.Test` answers every request.
- `bin/ci` runs every check. Run it before every push.
- `example/` is a mix project of its own. Its browser test runs the library's
  JavaScript, which no other test does. It needs `npm ci` and `npx playwright
  install chromium`.
- The library has no database. The tables in `test/support` belong to two test
  apps. After you change one, run `MIX_ENV=test mix
  ash_postgres.generate_migrations <name> --snapshot-path
  test/support/repo/resource_snapshots`.
