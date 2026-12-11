defmodule Workshop.Migrations.V17 do
  @moduledoc """
  Version 17: mock grids (docs/workshop.md, "Mock grids"):

    * `workshop_grids`: the layout of an agent's message whose images are a
      grid: the variants (`variants`, the columns), the pages (`pages`, the
      rows) and which image stands in which cell (`cells`, JSON
      `[{variant, page, file_id}]`, indexes into the two lists).

  Expand-only, the library's own tables alone: one new table whose one
  foreign key names `workshop_messages`. Nothing names `users` or a host
  table. `down` drops the table (`Workshop.Migration.down/1` refuses while
  it holds rows, unless `drop_data: true`).
  """

  use Ecto.Migration

  def up do
    create_if_not_exists table(:workshop_grids, primary_key: false) do
      add :message_id, references(:workshop_messages, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :variants, {:array, :text}, null: false
      add :pages, {:array, :text}, null: false
      add :cells, :jsonb, null: false
      add :inserted_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_grids, :workshop_grids_shape,
      check:
        "cardinality(variants) BETWEEN 1 AND 6 AND cardinality(pages) BETWEEN 1 AND 12 " <>
          "AND jsonb_typeof(cells) = 'array'"
    )
  end

  def down do
    drop_if_exists table(:workshop_grids)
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
