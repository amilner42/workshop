# A fresh database each run: the host's tables (test_users) and the
# Workshop's, from Workshop.Migration, as a host migration adds them.
config = Workshop.TestRepo.config()
_ = Ecto.Adapters.Postgres.storage_down(config)
:ok = Ecto.Adapters.Postgres.storage_up(config)

{:ok, _} =
  Supervisor.start_link([{Phoenix.PubSub, name: Workshop.TestPubSub}], strategy: :one_for_one)

{:ok, _} = Workshop.TestRepo.start_link()

Ecto.Migrator.run(Workshop.TestRepo, [{1, Workshop.TestMigration}], :up,
  all: true,
  log: false
)

{:ok, _} = Workshop.TestEndpoint.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Workshop.TestRepo, :manual)
# Telegram's stand-in keeps its calls in a table this process owns.
Workshop.TestTelegram.reset()
ExUnit.start()
