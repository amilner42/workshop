defmodule Workshop.TestMigration do
  @moduledoc false
  # The tests' host: the `users` table the library assumes (uuid `id`,
  # citext unique `name`), then the library's tables, as a host migration
  # adds them.
  use Ecto.Migration

  def up do
    execute("CREATE EXTENSION IF NOT EXISTS citext")

    create table(:users, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :name, :citext
    end

    create unique_index(:users, [:name])
    Workshop.Migration.up(version: 3)
  end

  def down do
    Workshop.Migration.down(version: 1)
    drop table(:users)
  end
end
