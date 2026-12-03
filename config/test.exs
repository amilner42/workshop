import Config

config :workshop, Workshop.TestRepo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "workshop_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 20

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
  # The knowledge base on (docs/host.md, "Truths (v10)"); a test turns it off.
  truths: true

config :phoenix, :json_library, Jason
config :logger, level: :warning
