import Config

# The tests' Postgres user: postgres, or WORKSHOP_TEST_PG_USER (and
# _PASSWORD). It needs CREATEDB; the query tests that need more (a role of
# their own, a superuser, extensions) are skipped, and said so, when it
# lacks it (test/test_helper.exs).
pg_user = System.get_env("WORKSHOP_TEST_PG_USER", "postgres")
pg_password = System.get_env("WORKSHOP_TEST_PG_PASSWORD", "postgres")

config :workshop, Workshop.TestRepo,
  username: pg_user,
  password: pg_password,
  hostname: "localhost",
  database: "workshop_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 20

# Saved queries run as a plain role made for the tests (test_helper.exs),
# as docs/host.md's fence asks; a superuser is refused outright.
config :workshop, Workshop.QueryTestRepo,
  username: "ws_query_test",
  password: "ws_query_test",
  hostname: "localhost",
  database: "workshop_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool_size: 6

# The tests' own user outside the sandbox, for the query tests' tables and
# grants, and (when it is a superuser) to show a superuser's queries refused.
config :workshop, Workshop.QueryAdminRepo,
  username: pg_user,
  password: pg_password,
  hostname: "localhost",
  database: "workshop_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool_size: 2

config :workshop, Workshop.TestEndpoint,
  url: [host: "localhost"],
  secret_key_base: String.duplicate("test-only-secret-", 5),
  pubsub_server: Workshop.TestPubSub,
  render_errors: [formats: [json: Workshop.TestErrorJSON], layout: false],
  server: false

config :workshop,
  repo: Workshop.TestRepo,
  pubsub: Workshop.TestPubSub,
  host: Workshop.TestHost,
  # The handlers' IO, through a stand-in that a test may override per
  # process (test/support/test_store.ex); it is Workshop.Store otherwise.
  store: Workshop.TestStore,
  # Telegram is never called: a stand-in answers (test/support/test_telegram.ex).
  # Its secret and public origin are set only by the tests that use it.
  telegram_http: Workshop.TestTelegram,
  telegram_tuning: [backoff_ms: 5, max_wait_ms: 50, timeout_ms: 1_000],
  # Saved queries run on a repo of their own, outside the sandbox (a run
  # is its own read-only transaction, which a sandbox's savepoint cannot
  # be), with a short timeout so the slow cases stay quick.
  query_repo: Workshop.QueryTestRepo,
  query_timeout_ms: 1_000

config :phoenix, :json_library, Jason
config :logger, level: :warning
