defmodule Workshop.Migrations.V13 do
  @moduledoc """
  Version 13: saved queries (docs/workshop.md, "Queries"):

    * `workshop_queries`: every version of every saved query, one row a
      version, kept the way docs keep theirs (`Workshop.Migrations.V12`):
      `base_id` and `version` say which query and in what order,
      `superseded` marks every version but the latest, a query's current
      row is the one not superseded (one a query; its `name` is unique
      among current rows and never changes). A row holds the query as it
      was then (`description`, `sql`), whether it was deleted
      (`deleted_at`), who made it (`actor_kind`, `actor_role`,
      `actor_user`, `actor_agent`, `actor_person`) and why (`why`).

  Expand-only: one new table. Two foreign keys name `users` (`actor_user`,
  `actor_person`), so creating the table takes SHARE ROW EXCLUSIVE on
  `users` for the transaction's length; no row of `users` is read or
  written. `down` drops the table (`Workshop.Migration.down/1` refuses
  while it holds a row, unless `drop_data: true`).
  """

  use Ecto.Migration

  # As v12: one-line fields hold no control character, separator or
  # bidirectional mark (the regex escapes are the engine's).
  @plain ~S"'[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'"

  def up do
    create_if_not_exists table(:workshop_queries, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :base_id, :bigint, null: false
      add :version, :integer, null: false
      add :superseded, :boolean, null: false, default: false
      add :name, :text, null: false
      add :description, :text, null: false
      add :sql, :text, null: false
      add :why, :text, null: false
      add :actor_kind, :text, null: false
      add :actor_role, :text
      add :actor_user, references(:users, type: :uuid, on_delete: :nilify_all)
      add :actor_agent, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :actor_person, references(:users, type: :uuid, on_delete: :nilify_all)
      add :deleted_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_queries, :workshop_queries_version, check: "version >= 1")

    constraint!(:workshop_queries, :workshop_queries_name,
      check: "name ~ '^[a-z][a-z0-9-]{0,39}$'"
    )

    constraint!(:workshop_queries, :workshop_queries_description,
      check: "char_length(description) BETWEEN 1 AND 280 AND description !~ #{@plain}"
    )

    constraint!(:workshop_queries, :workshop_queries_sql,
      check: "char_length(sql) BETWEEN 1 AND 10000"
    )

    constraint!(:workshop_queries, :workshop_queries_why,
      check: "char_length(why) BETWEEN 1 AND 500 AND why !~ #{@plain}"
    )

    constraint!(:workshop_queries, :workshop_queries_actor_kind,
      check: "actor_kind IN ('user', 'deployer', 'builder')"
    )

    constraint!(:workshop_queries, :workshop_queries_actor_role,
      check: "actor_role IS NULL OR (actor_kind = 'user' AND actor_role IN ('owner', 'member'))"
    )

    create_if_not_exists unique_index(:workshop_queries, [:base_id, :version],
                           name: :workshop_queries_base_version
                         )

    create_if_not_exists unique_index(:workshop_queries, [:base_id],
                           where: "NOT superseded",
                           name: :workshop_queries_one_current
                         )

    create_if_not_exists unique_index(:workshop_queries, [:name],
                           where: "NOT superseded",
                           name: :workshop_queries_current_name
                         )
  end

  def down do
    drop_if_exists table(:workshop_queries)
  end

  # A check, added only when no constraint of that name exists.
  defp constraint!(table, name, check: check) do
    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = '#{name}'
                       AND conrelid = to_regclass('#{table}')) THEN
        ALTER TABLE #{table} ADD CONSTRAINT #{name} CHECK (#{check});
      END IF;
    END $$
    """)
  end
end
