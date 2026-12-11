defmodule Workshop.Migrations.V12 do
  @moduledoc """
  Version 12: docs (docs/workshop.md, "Docs"):

    * `workshop_docs`: every version of every doc, one row a version.
      `base_id` (the first version's id) and `version` (1, 2, ...) say
      which doc and in what order; `superseded` is true once a newer
      version replaced the row. A doc's current row is the one not
      superseded: one a doc (a partial unique index), and its `slug` is
      unique among current rows (a deleted doc keeps its slug reserved, so
      it can be undeleted). A row holds the whole doc as it was then
      (`title`, `summary`, `body` in Markdown, `tags` as slugs), whether it
      was deleted (`deleted_at`: a delete and an undelete are versions too),
      who made it (`actor_kind`: `user`, `deployer`, `builder` or
      `library`; the person `actor_user`, the builder `actor_agent` and its
      person `actor_person`, each set null if that row goes) and why
      (`why`, required). `orientation` marks the one doc every app has:
      one current orientation (a partial unique index) that can never be
      deleted (a check). `search` is generated (title, summary, body).
    * `workshop_doc_tags`: the tags a doc may carry: a `slug`
      (`scope:value` makes a scope; a doc carries one tag a scope), a
      `description`, a `color` (one of eight names), who made it.

  Expand-only: two new tables. Three foreign keys name `users`
  (`actor_user`, `actor_person`, `created_by`), so creating the two tables
  takes SHARE ROW EXCLUSIVE on `users` for the transaction's length; no
  row of `users` is read or written. `down` drops both tables
  (`Workshop.Migration.down/1` refuses while any doc or tag was written
  by anybody but the library, unless `drop_data: true`).
  """

  use Ecto.Migration

  @search "setweight(to_tsvector('english'::regconfig, title), 'A') || " <>
            "setweight(to_tsvector('english'::regconfig, coalesce(summary, '')), 'B') || " <>
            "setweight(to_tsvector('english'::regconfig, body), 'C')"

  # One-line fields hold no control character (a tab, ESC, C1), no line
  # or paragraph separator and no bidirectional mark or override: the
  # regex escapes are the engine's (a plain string literal), so the
  # statement itself stays printable.
  @plain ~S"'[\x01-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]'"

  def up do
    create_if_not_exists table(:workshop_docs, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :base_id, :bigint, null: false
      add :version, :integer, null: false
      add :superseded, :boolean, null: false, default: false
      add :slug, :text, null: false
      add :title, :text, null: false
      add :summary, :text
      add :body, :text, null: false
      add :tags, {:array, :text}, null: false, default: fragment("'{}'::text[]")
      add :orientation, :boolean, null: false, default: false
      add :why, :text, null: false
      add :actor_kind, :text, null: false
      # A person's role when they wrote this version (owner or member);
      # null for an agent and the library.
      add :actor_role, :text
      add :actor_user, references(:users, type: :uuid, on_delete: :nilify_all)
      add :actor_agent, references(:workshop_agents, type: :bigint, on_delete: :nilify_all)
      add :actor_person, references(:users, type: :uuid, on_delete: :nilify_all)
      add :deleted_at, :utc_datetime_usec
      add :inserted_at, :utc_datetime_usec, null: false
      add :search, :tsvector, generated: "ALWAYS AS (#{@search}) STORED"
    end

    constraint!(:workshop_docs, :workshop_docs_version, check: "version >= 1")

    constraint!(:workshop_docs, :workshop_docs_actor_role,
      check: "actor_role IS NULL OR (actor_kind = 'user' AND actor_role IN ('owner', 'member'))"
    )

    constraint!(:workshop_docs, :workshop_docs_slug, check: "slug ~ '^[a-z0-9][a-z0-9-]{0,59}$'")

    constraint!(:workshop_docs, :workshop_docs_title,
      check: "char_length(title) BETWEEN 1 AND 200 AND title !~ #{@plain}"
    )

    constraint!(:workshop_docs, :workshop_docs_summary,
      check:
        "summary IS NULL OR (char_length(summary) BETWEEN 1 AND 255 AND summary !~ #{@plain})"
    )

    constraint!(:workshop_docs, :workshop_docs_body,
      check: "char_length(body) <= 100000 AND octet_length(body) <= 400000"
    )

    constraint!(:workshop_docs, :workshop_docs_tags, check: "cardinality(tags) <= 16")

    constraint!(:workshop_docs, :workshop_docs_why,
      check: "char_length(why) BETWEEN 1 AND 500 AND why !~ #{@plain}"
    )

    constraint!(:workshop_docs, :workshop_docs_actor_kind,
      check: "actor_kind IN ('user', 'deployer', 'builder', 'library')"
    )

    # The orientation is never deleted: unrepresentable, not merely refused.
    constraint!(:workshop_docs, :workshop_docs_orientation_kept,
      check: "NOT (orientation AND deleted_at IS NOT NULL)"
    )

    create_if_not_exists unique_index(:workshop_docs, [:base_id, :version],
                           name: :workshop_docs_base_version
                         )

    # One current row a doc: a new version without superseding fails here.
    create_if_not_exists unique_index(:workshop_docs, [:base_id],
                           where: "NOT superseded",
                           name: :workshop_docs_one_current
                         )

    create_if_not_exists unique_index(:workshop_docs, [:slug],
                           where: "NOT superseded",
                           name: :workshop_docs_current_slug
                         )

    create_if_not_exists unique_index(:workshop_docs, ["(orientation)"],
                           where: "orientation AND NOT superseded",
                           name: :workshop_docs_one_orientation
                         )

    create_if_not_exists index(:workshop_docs, [:tags],
                           using: "GIN",
                           where: "NOT superseded",
                           name: :workshop_docs_tags_index
                         )

    create_if_not_exists index(:workshop_docs, [:search],
                           using: "GIN",
                           where: "NOT superseded",
                           name: :workshop_docs_search_index
                         )

    create_if_not_exists index(:workshop_docs, [:inserted_at, :id],
                           where: "NOT superseded",
                           name: :workshop_docs_current_recent
                         )

    create_if_not_exists table(:workshop_doc_tags, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :slug, :text, null: false
      add :description, :text, null: false
      add :color, :text, null: false
      add :created_by, references(:users, type: :uuid, on_delete: :nilify_all)
      add :inserted_at, :utc_datetime_usec, null: false
      add :updated_at, :utc_datetime_usec, null: false
    end

    constraint!(:workshop_doc_tags, :workshop_doc_tags_slug,
      check: "slug ~ '^[a-z0-9][a-z0-9-]{0,31}(:[a-z0-9][a-z0-9-]{0,31})?$'"
    )

    constraint!(:workshop_doc_tags, :workshop_doc_tags_description,
      check: "char_length(description) BETWEEN 1 AND 280 AND description !~ #{@plain}"
    )

    constraint!(:workshop_doc_tags, :workshop_doc_tags_color,
      check: "color IN ('grey', 'blue', 'green', 'amber', 'red', 'pink', 'violet', 'ink')"
    )

    create_if_not_exists unique_index(:workshop_doc_tags, [:slug],
                           name: :workshop_doc_tags_slug_unique
                         )
  end

  def down do
    drop_if_exists table(:workshop_doc_tags)
    drop_if_exists table(:workshop_docs)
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
