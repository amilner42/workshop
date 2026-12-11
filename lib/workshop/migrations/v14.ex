defmodule Workshop.Migrations.V14 do
  @moduledoc """
  Version 14: saved views of the docs (docs/workshop.md, "Views"):

    * `workshop_doc_views`: a named way to see the docs: the tags a doc
      must carry (`tags`), an optional "edited within" window
      (`edited_days`), a tag scope to group by (`group_by`), an order
      (`sort`: `recent` or `title`) and a layout (`layout`: `list` or
      `board`). Not versioned: who last changed it (`updated_kind`,
      `updated_by`, `updated_agent`) and when.
    * `workshop_doc_tags.position`: a tag's place within its scope (0 to
      999, or none: then by name), for a board's columns and the tag
      lists.

  Expand-only: one new table, and one nullable column with no default on
  `workshop_doc_tags` (a catalog change; adding its check reads that
  table, of at most a few hundred rows, under its lock). One foreign key names `users`
  (`updated_by`), so creating the table takes SHARE ROW EXCLUSIVE on
  `users` for the transaction's length; no row of `users` is read or
  written. `down` drops the table (`Workshop.Migration.down/1` refuses
  while it holds a row, unless `drop_data: true`).
  """

  use Ecto.Migration

  @plain ~S"'[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'"

  def up do
    create_if_not_exists table(:workshop_doc_views, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :slug, :text, null: false
      add :name, :text, null: false
      add :tags, {:array, :text}, null: false, default: fragment("'{}'::text[]")
      add :edited_days, :integer
      add :group_by, :text
      add :sort, :text, null: false, default: "recent"
      add :layout, :text, null: false, default: "list"
      add :updated_kind, :text, null: false
      add :updated_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :updated_agent, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
      add :updated_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_doc_views, :workshop_doc_views_slug,
      check: "slug ~ '^[a-z0-9][a-z0-9-]{0,39}$'"
    )

    constraint!(:workshop_doc_views, :workshop_doc_views_name,
      check: "char_length(name) BETWEEN 1 AND 60 AND name !~ #{@plain}"
    )

    constraint!(:workshop_doc_views, :workshop_doc_views_shape,
      check:
        "cardinality(tags) <= 16 AND (edited_days IS NULL OR edited_days BETWEEN 1 AND 365) " <>
          "AND (group_by IS NULL OR group_by ~ '^[a-z0-9][a-z0-9-]{0,31}$') " <>
          "AND sort IN ('recent', 'title') AND layout IN ('list', 'board') " <>
          "AND updated_kind IN ('user', 'deployer', 'builder')"
    )

    create_if_not_exists unique_index(:workshop_doc_views, [:slug],
                           name: :workshop_doc_views_slug_unique
                         )

    alter table(:workshop_doc_tags) do
      add_if_not_exists :position, :integer
    end

    constraint!(:workshop_doc_tags, :workshop_doc_tags_position,
      check: "position IS NULL OR position BETWEEN 0 AND 999"
    )
  end

  def down do
    drop_if_exists table(:workshop_doc_views)

    alter table(:workshop_doc_tags) do
      remove_if_exists :position, :integer
    end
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
