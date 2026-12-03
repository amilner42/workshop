defmodule Workshop.Migrations.V11 do
  @moduledoc """
  Version 11: SHA-256 commits (docs/host.md, "SHA-256 commits (v11)").

    * `workshop_releases_sha`, v1's check that a release's `sha` is 40
      lowercase hex, is replaced by the same rule widened to 40 or 64: a
      host whose git uses SHA-256 object ids records its releases. The new
      check is validated as it is added (one scan of `workshop_releases`,
      under the ACCESS EXCLUSIVE lock the replacement takes on that table
      alone). No other table is named; `users` is never touched.

  Expand-only: a check relaxed. Every row v10 allowed is allowed; code from
  before v11 never writes a 64-hex sha (its own check refuses one) and
  reads every row as before.

  `down` deletes the releases recorded with a 64-hex commit (counted first
  by `Workshop.Migration.down/1`, which refuses over any unless
  `drop_data: true`), then puts v1's check back.
  """

  use Ecto.Migration

  @sha_v1 "sha ~ '^[0-9a-f]{40}$'"
  @sha_v11 "sha ~ '^([0-9a-f]{40}|[0-9a-f]{64})$'"

  def up do
    # v1's rule widened, only while it is not already (its definition does
    # not yet name the 64).
    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'workshop_releases_sha'
                       AND conrelid = to_regclass('workshop_releases')
                       AND pg_get_constraintdef(oid) LIKE '%{64}%') THEN
        ALTER TABLE workshop_releases DROP CONSTRAINT IF EXISTS workshop_releases_sha,
          ADD CONSTRAINT workshop_releases_sha CHECK (#{@sha_v11});
      END IF;
    END $$
    """)
  end

  def down do
    execute("DELETE FROM workshop_releases WHERE NOT (#{@sha_v1})")

    execute(
      "ALTER TABLE workshop_releases DROP CONSTRAINT IF EXISTS workshop_releases_sha, " <>
        "ADD CONSTRAINT workshop_releases_sha CHECK (#{@sha_v1})"
    )
  end
end
