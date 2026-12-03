---
name: postgres-migrations
description: Use when writing or reviewing an Ecto migration for PostgreSQL in an app that migrates while the previous release is still serving (rolling deploys, migrate on boot). Covers locks, lock_timeout, concurrent indexes, constraint and NOT NULL recipes, backfills and expand-only sequencing; not for query tuning or greenfield schema design.
---

# Safe Ecto migrations on PostgreSQL 16 (rolling deploys)

## 1. Apply the test first: old code on the new schema
The new release migrates at boot while the old one keeps serving (and, after
a rollback, serves for good). A migration is acceptable only if **the previous
release works unchanged on the migrated schema**:

- Old Ecto schemas select every declared field by name: a dropped or renamed
  column breaks every query on that table.
- Old code inserts without the new column: a new `NOT NULL` column needs a default.
- A new constraint, unique index or column type also applies to old code.

So migrations are **expand-only**: tables, nullable or constant-default columns,
indexes, constraints old code satisfies. Removing or renaming is a later step,
shipped once no running code uses the old shape.

## 2. Know the lock each statement takes
Every lock is held until its transaction ends. Conflicting requests queue: an
ACCESS EXCLUSIVE request waiting behind one long query also holds up every
later query on the table, reads included.

| Statement | Lock | Blocks |
|---|---|---|
| `SELECT` | ACCESS SHARE | only ACCESS EXCLUSIVE |
| `INSERT` / `UPDATE` / `DELETE` | ROW EXCLUSIVE | SHARE and stronger |
| `CREATE INDEX` | SHARE | all writes, for the whole build |
| `CREATE INDEX CONCURRENTLY` | SHARE UPDATE EXCLUSIVE | other DDL, VACUUM, another concurrent build; not reads or writes |
| `VALIDATE CONSTRAINT` | SHARE UPDATE EXCLUSIVE (plus ROW SHARE on the referenced table for a foreign key) | other DDL; not reads or writes |
| `ADD FOREIGN KEY` (validated or `NOT VALID`) | SHARE ROW EXCLUSIVE on **both** tables | writes on both tables |
| `CREATE TABLE ... REFERENCES parent` | SHARE ROW EXCLUSIVE on the parent | writes to the parent, until commit |
| Other `ALTER TABLE` forms (`ADD/DROP COLUMN`, `SET/DROP DEFAULT`, `SET/DROP NOT NULL`, `ADD CHECK`, `USING INDEX`, `RENAME`, `TYPE`); `DROP TABLE`, `TRUNCATE`, `REINDEX`, `VACUUM FULL`, plain `DROP INDEX` | ACCESS EXCLUSIVE | everything, reads included |

ACCESS EXCLUSIVE is fine when brief and metadata-only, an outage when it scans
or rewrites; the recipes keep it metadata-only. To check a statement, run it on
a copy inside `BEGIN; ... ROLLBACK;` and before the rollback read
`SELECT relation::regclass, mode FROM pg_locks WHERE pid = pg_backend_pid();`;
with `SET client_min_messages = debug1` a rewrite logs `rewriting table` and a
full scan `verifying table`.

## 3. Never take a weaker lock on a table, then a stronger one, in one transaction
A migration that creates `child` with `REFERENCES parent` holds SHARE ROW
EXCLUSIVE on `parent` to commit. If it later runs DDL on `parent` (ADD COLUMN,
any ACCESS EXCLUSIVE step), it is upgrading its lock. An app transaction that
has read `parent` (ACCESS SHARE) and then writes it (ROW EXCLUSIVE) now waits
for the migration while the migration waits for it: a deadlock. Postgres
detects it at once and aborts whichever transaction asked second, the app's
request or the migration. Fix: inside one transaction, take the strongest lock
on each table first (the `parent` DDL before `create table(:child)`), or split
into two migrations so each transaction holds one kind of lock on that table.
A migration aborted this way rolls back whole and can simply run again.

## 4. Know what Ecto wraps around a migration
- Each migration is one transaction unless `@disable_ddl_transaction`: every
  lock is held to its end. One risky operation per migration.
- `migration_lock` keeps two booting nodes apart. The default `:table_lock`
  wraps the run in a transaction; `:pg_advisory_lock` does not, allows
  concurrent index builds, and needs a session (no transaction-mode pooler).
- `after_begin/0` runs only inside a transaction. `--log-migrations-sql` prints
  the SQL. `modify/3` always emits `ALTER COLUMN ... TYPE`: use `execute/2`.

## 5. Set a lock_timeout on every transactional migration
Ecto has no option for it. Use a shared module, and point the generator at it
(`config :ecto_sql, migration_module: MyApp.Migration`):
```elixir
defmodule MyApp.Migration do
  defmacro __using__(_opts) do
    quote do
      use Ecto.Migration

      def after_begin do
        repo().query!("SET LOCAL lock_timeout TO '5s'")
      end
    end
  end
end
```

`SET LOCAL`: a plain `SET` stays on the pooled connection. On timeout the
migration rolls back and the boot fails instead of stalling traffic; find the
blocker in `pg_stat_activity` and redeploy.

A role's `statement_timeout` applies to migrations too and would cancel a long
VALIDATE or backfill: in `after_begin` also `SET LOCAL statement_timeout TO 0`
(or a generous limit). With no transaction `SET LOCAL` only warns, and Ecto may
send each statement on another pooled connection: run a concurrent build with
`repo().query!` inside `repo().checkout(fn -> ... end)`, `SET statement_timeout
TO 0` before it, `RESET statement_timeout` in an `after`. Put it in `up/0` and
`down/0`, never `change/0`: a direct query is not reversed and runs on rollback.

## 6. Recipes
**Add a column.** Nullable, or with a non-volatile default, is metadata-only
(no rewrite since PG 11): `add :approved, :boolean, default: false, null: false`.
`now()` is STABLE, so `default: fragment("now()")` is also metadata-only (every
existing row gets the migration's timestamp). A VOLATILE default
(`clock_timestamp()`, `gen_random_uuid()`) rewrites the table under ACCESS
EXCLUSIVE: add the column nullable, backfill (section 7), then set the default.
Change a default with `execute/2` (`ALTER COLUMN c SET DEFAULT ...`), not `modify/3`.

**Index.** One index per migration, nothing else in it:

```elixir
@disable_ddl_transaction true
@disable_migration_lock true   # only when migration_lock is :table_lock

def change do
  create_if_not_exists index(:posts, [:slug], concurrently: true)
end
```

Without the migration lock both nodes may run it; `if_not_exists` and a boot
that fails once are the cost. A failed concurrent build (a duplicate in a unique
build, a `lock_timeout` set on the role, a cancel) leaves an INVALID index that
serves no reads, may still slow writes, and that `IF NOT EXISTS` skips: find it
(`SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid`), drop it
concurrently, retry.

**Foreign key.** Migration A adds it unvalidated (no scan; with the new column
a brief ACCESS EXCLUSIVE on `posts`); migration B validates it (scans, under
SHARE UPDATE EXCLUSIVE). Ecto names it `"#{table}_#{column}_fkey"`:
```elixir
# A
alter table(:posts), do: add(:group_id, references(:groups, validate: false))
# B
execute "ALTER TABLE posts VALIDATE CONSTRAINT posts_group_id_fkey", ""
```

Index the referencing column (concurrently, its own migration): Postgres does
not, and deletes on the parent scan the child without it.

**Check constraint.** Same two steps: `create constraint(:products, :price_positive,
check: "price > 0", validate: false)` (brief ACCESS EXCLUSIVE; checks new writes
only), then `VALIDATE CONSTRAINT price_positive` in a later migration.

**NOT NULL on an existing column.** `SET NOT NULL` alone scans the table under
ACCESS EXCLUSIVE. The unvalidated CHECK rejects NULL writes at once, the old
release's included. A default (metadata-only) covers only writes that omit the
column: also confirm no running release writes NULL explicitly (an update to
nil, `insert_all` with nil). Then: (1) add `CHECK (active IS NOT NULL)`
with `validate: false`; (2) backfill nulls; (3) validate it; (4) next migration,
`execute "ALTER TABLE products ALTER COLUMN active SET NOT NULL", "ALTER TABLE products ALTER COLUMN active DROP NOT NULL"`
(no scan: the valid CHECK proves it), then drop the CHECK.

**Unique.** A concurrent unique index already enforces it and matches Ecto's
`unique_constraint/3` default name. To make it a constraint, `ADD CONSTRAINT
posts_slug_index UNIQUE USING INDEX posts_slug_index` (another name renames it).

**Rename or retype.** Not in place. Rename only in Ecto (`field :precipitation,
:float, source: :prcp`), or expand and contract: add, write both, backfill, read
the new, stop declaring the old, drop it. No rewrite (brief ACCESS EXCLUSIVE):
`varchar(n)` to `text`, `timestamp` to `timestamptz` in a UTC session (PG 12+).
`int` to `bigint` rewrites.

**Drop.** Deploy 1 removes the field from every Ecto schema and query; deploy 2,
once no machine runs the old release, drops the column.

## 7. Backfill outside the schema migration
Not in the boot migration (one transaction holding row locks; a slow boot
holds up the deploy). Use an operator task in raw SQL (never the app's schemas,
which change later): keyset batches on the primary key, each its own short
transaction, a short sleep between them:
```sql
WITH batch AS (
  UPDATE posts SET approved = false
  WHERE id IN (SELECT id FROM posts WHERE approved IS NULL AND id > $1
               ORDER BY id LIMIT 1000)
  RETURNING id)
SELECT max(id) FROM batch;   -- the next $1; stop when it is NULL
```

## 8. Before you hand it over
- The previous release works on the migrated schema (the host's instructions
  say whether its check command tests this).
- Up, down, up runs clean on a database with realistic row counts. Where
  the host's migrations are expand-only with a no-op down, that does not
  apply: instead apply the migration to a copy of the schema with the
  previous release's code still running against it.
- No migration that has run anywhere was edited or deleted (it will not run
  again); no data change shares a transactional migration with DDL.
