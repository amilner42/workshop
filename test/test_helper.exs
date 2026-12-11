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

# What the tests' Postgres user may do outside its database decides which
# query tests run. Made outside the test database, and only when allowed:
#   * ws_query_test, a cluster-wide LOGIN role (NOSUPERUSER, NOCREATEDB,
#     NOCREATEROLE, password ws_query_test), made once and kept: saved
#     queries run as it, as docs/host.md's fence asks. Given CONNECT on the
#     test database and USAGE on its public schema (gone with the database).
#   * superuser tests: write pg_index (an invalid index), grant it a predefined role, CREATE EXTENSION dblink
#     and postgres_fdw, REVOKE pg_logical_emit_message from PUBLIC, each
#     undone by its test.
[[super?, createrole?, role?, extensions?]] =
  Workshop.TestRepo.query!(
    "SELECT r.rolsuper, r.rolcreaterole, " <>
      "EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ws_query_test'), " <>
      "(SELECT count(*) = 2 FROM pg_available_extensions WHERE name IN ('dblink', 'postgres_fdw')) " <>
      "FROM pg_roles r WHERE r.rolname = current_user",
    []
  ).rows

role? =
  role? or
    ((super? or createrole?) and
       match?(
         {:ok, _},
         Workshop.TestRepo.query(
           "CREATE ROLE ws_query_test LOGIN PASSWORD 'ws_query_test' NOSUPERUSER NOCREATEDB NOCREATEROLE",
           []
         )
       ))

if role? do
  Workshop.TestRepo.query!(
    "GRANT CONNECT ON DATABASE \"#{config[:database]}\" TO ws_query_test",
    []
  )

  Workshop.TestRepo.query!("GRANT USAGE ON SCHEMA public TO ws_query_test", [])
  {:ok, _} = Workshop.QueryTestRepo.start_link()
end

{:ok, _} = Workshop.QueryAdminRepo.start_link()

skips =
  [
    {not role?, :pg_query_role,
     "no role ws_query_test, and #{config[:username]} may not create one (CREATEROLE)"},
    {not super?, :pg_superuser, "#{config[:username]} is not a superuser"},
    {not extensions?, :pg_extensions, "dblink or postgres_fdw is not installed"}
  ]
  |> Enum.filter(fn {skip?, _, _} -> skip? end)

for {_, tag, why} <- skips,
    do: IO.puts("Skipping the tests tagged #{tag}: #{why}.")

{:ok, _} = Workshop.TestEndpoint.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Workshop.TestRepo, :manual)
# Telegram's stand-in keeps its calls in a table this process owns.
Workshop.TestTelegram.reset()
ExUnit.start(exclude: Enum.map(skips, fn {_, tag, _} -> tag end))
