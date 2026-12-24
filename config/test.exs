import Config

# The library has no database. These tables belong to the test apps in
# `test/support`.
config :ash_storeroom,
  ecto_repos: [AshStoreroom.TestRepo],
  ash_domains: [AshStoreroom.TestShops]

database = [
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "ash_storeroom_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10
]

config :ash_storeroom, AshStoreroom.TestRepo, [priv: "test/support/repo"] ++ database
config :ash_storeroom, AshStoreroom.TestReplica, Keyword.put(database, :pool_size, 2)

config :ash_storeroom, Oban, repo: AshStoreroom.TestRepo, testing: :manual, queues: false

# The settings `mix igniter.install ash` writes for a new app.
config :ash,
  allow_forbidden_field_for_relationships_by_default: true,
  include_embedded_source_by_default?: false,
  show_keysets_for_all_actions?: false,
  default_page_type: :keyset,
  policies: [no_filter_static_forbidden_reads?: false, show_policy_breakdowns?: true],
  keep_read_action_loads_when_loading?: false,
  default_actions_require_atomic?: true,
  read_action_after_action_hooks_in_order?: true,
  bulk_actions_default_to_errors?: true,
  transaction_rollback_on_error?: true,
  redact_sensitive_values_in_errors?: true,
  infer_generic_action_reactors?: false,
  many_to_many_destroy_destination_on_match?: true,
  known_types: [AshPostgres.Timestamptz, AshPostgres.TimestamptzUsec],
  disable_async?: true

config :logger, level: :debug
config :logger, :default_handler, level: :warning

# An open page reads its store again this often, in milliseconds.
config :ash_storeroom, :check_interval, 200

# The embedded pages in `test/support/test_web.ex`. No test opens a port.
config :ash_storeroom, AshStoreroom.TestWeb.Endpoint,
  secret_key_base: String.duplicate("only-for-tests-", 5),
  live_view: [signing_salt: "only-for-tests"],
  render_errors: [formats: [html: AshStoreroom.TestWeb.Layouts], layout: false],
  server: false

config :phoenix, :filter_parameters, ["password", "id_token"]
config :phoenix, :json_library, JSON
