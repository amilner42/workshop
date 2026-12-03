# VENDOR: postgres-migrations

Drafted 2026-12-02. Every upstream file was read as text at a pinned commit; no
code, script or installer from any upstream was run.

## Sources

### 1. fly-apps/safe-ecto-migrations

- Repo: https://github.com/fly-apps/safe-ecto-migrations
- Commit: `9a3646f41b356d736581a9b6b4cbc71be827e1f4`
- Files read in full: `README.md`, `Anatomy.md`, `Backfilling.md`, `LICENSE`
  (the whole tree; `CHANGELOG.md` not relevant).
- Licence: MIT. Copyright lines from `LICENSE`:
  - `Copyright (c) 2021 David Bernheisel`
  - `Copyright (c) 2013 Bob Remeika and David Waller, 2015-2021 Andrew Kane`
    (second MIT block, carried over from strong_migrations)
- Taken, near-verbatim (short code only): the `create constraint(..., check:
  "active IS NOT NULL", validate: false)` / `VALIDATE CONSTRAINT` / `SET NOT
  NULL` execute strings; the `field :precipitation, :float, source: :prcp` /
  `schema "weather"` rename-in-Ecto example; the `@disable_ddl_transaction` +
  `@disable_migration_lock` + `concurrently: true` index shape; the
  `after_begin` shared-migration-module pattern (rewritten to `SET LOCAL` and
  `repo().query!`).
- Taken as ideas, restated: recipe list (index, FK, column default, change
  default, type change, drop, rename, check, NOT NULL), "do not use `modify/3`",
  Ecto's nested transaction and migration lock (Anatomy), `pg_locks`
  inspection, `lock_timeout` placement options, backfill principles (outside a
  transaction, batched, throttled, resumable, raw SQL or snapshot schema).
- Dropped: MySQL/MariaDB notes (not the target stack); squashing migrations
  (`ecto.dump`/`ecto.load`; not about safety); JSON column section (cut for
  length; jsonb is Ecto's `:map` default anyway); timing anecdotes ("165
  seconds for 100M rows"); the long Elixir backfill modules (replaced by one
  SQL statement; see Corrections 9); sponsor/credits text.

### 2. timescale/pg-aiguide

- Repo: https://github.com/timescale/pg-aiguide
- Commit: `1aef6e452b97fae580d57677a807fd0d601ddc7b`
- Files read in full: `skills/postgres-database-migration/SKILL.md`,
  `references/backfill-strategies.md`, `references/complete-example.md`,
  `references/validation-queries.md`, `LICENSE`, `NOTICE`.
- Licence: Apache-2.0. `NOTICE` line: `Copyright 2025 Timescale, Inc., d/b/a
  Tiger Data`.
- Taken: ideas only, restated in new words: lock-level table as a format (its
  entries re-derived from the PostgreSQL docs, several of its rows were wrong;
  see Corrections), lock-queue pile-up behind a waiting ACCESS EXCLUSIVE,
  "check for INVALID indexes after a concurrent build", unique constraint via
  `UNIQUE USING INDEX`, rewrite-free type changes, keyset-batched backfill.
  No sentence or code block was copied, so the Apache-2.0 licence text and
  NOTICE need not travel with SKILL.md; attribution is given here anyway.
- Dropped: database-fork testing and the named hosting/proxy vendors
  (marketing, not relevant); PL/pgSQL retry loop and `LOCK ... NOWAIT`
  pattern (the Ecto callback plus a failed boot covers it); primary-key
  redefinition recipe (rare, longer than it earns); rollback-planning tables;
  validation query collection (generic); replication-lag, subtransaction and
  autovacuum-wraparound notes (unverified or out of scope); the
  `statement_timeout` guidance (no verified Ecto default to anchor it).

### 3. supabase/agent-skills

- Repo: https://github.com/supabase/agent-skills
- Commit: `c9be0e931b7930f7d02126d04774d904c381e7d7`
- Files read in full under `skills/supabase-postgres-best-practices/`:
  `SKILL.md`, `references/lock-short-transactions.md`,
  `references/lock-deadlock-prevention.md`, `references/schema-constraints.md`,
  `references/schema-foreign-key-indexes.md`, `references/schema-data-types.md`,
  `references/_sections.md`; plus root `LICENSE`. The other references
  (RLS, connection pooling, query tuning, pgmq, full-text search, etc.) were
  listed but judged out of scope by filename and not used.
- Licence: MIT. Copyright line: `Copyright (c) 2026 Supabase`.
- Taken: ideas only, restated: index the referencing column of a foreign key
  (Postgres does not); `ADD CONSTRAINT IF NOT EXISTS` does not exist (not
  used in the skill, but confirmed); keep transactions short.
- Dropped: RLS, pgmq, platform-specific notes, deadlock ordering and data-type
  advice (application or design topics, not migration safety).

## Licence of SKILL.md

SKILL.md is distributed under the **MIT License**. It contains short code
passages copied from fly-apps/safe-ecto-migrations (MIT), so the following
must travel with it (the full text is in `LICENSE-upstream.txt`):

```
Portions of this skill are derived from fly-apps/safe-ecto-migrations
(https://github.com/fly-apps/safe-ecto-migrations, commit
9a3646f41b356d736581a9b6b4cbc71be827e1f4), MIT License,
Copyright (c) 2021 David Bernheisel;
Copyright (c) 2013 Bob Remeika and David Waller, 2015-2021 Andrew Kane.
See LICENSE-upstream.txt for the full licence text.
```

Ideas from timescale/pg-aiguide (Apache-2.0, Copyright 2025 Timescale, Inc.,
d/b/a Tiger Data) and supabase/agent-skills (MIT, Copyright (c) 2026 Supabase)
are restated in original words; no licence text is required for them, and
they are credited here as a courtesy.

## Corrections

Every claim below was removed or corrected against a primary doc.

1. **pg-aiguide: `ADD CONSTRAINT ... NOT VALID` takes SHARE UPDATE EXCLUSIVE.**
   Wrong. Most `ADD table_constraint` forms (CHECK included, NOT VALID or not)
   take ACCESS EXCLUSIVE; `ADD FOREIGN KEY` takes SHARE ROW EXCLUSIVE on both
   the table and the referenced table. Only `VALIDATE CONSTRAINT` is SHARE
   UPDATE EXCLUSIVE. https://www.postgresql.org/docs/16/sql-altertable.html
2. **pg-aiguide: PG 18 `ALTER COLUMN ... SET NOT NULL NOT VALID` and
   `VALIDATE NOT NULL ON col`.** Neither form is in the PG 18 ALTER TABLE
   synopsis. PG 18 allows NOT VALID on not-null constraints through the
   table-constraint form, which by the grammar would be
   `ADD CONSTRAINT name NOT NULL col NOT VALID` then `VALIDATE CONSTRAINT name`
   (derived from the synopsis, not executed). Left out of the skill, which
   targets PG 16, where NOT VALID is only for CHECK and FOREIGN KEY.
   https://www.postgresql.org/docs/18/sql-altertable.html,
   https://www.postgresql.org/docs/16/sql-altertable.html
3. **pg-aiguide: `TIMESTAMP` to `TIMESTAMPTZ` always rewrites.** Since PG 12
   it does not when the session time zone is UTC.
   https://www.postgresql.org/docs/release/12.0/
4. **pg-aiguide: `DROP COLUMN` space "reclaimed by VACUUM over time".** The
   docs say the space is reclaimed as existing rows are updated, or at once by
   a table-rewriting ALTER TABLE. Restated that way.
   https://www.postgresql.org/docs/16/sql-altertable.html
5. **pg-aiguide: `DROP INDEX CONCURRENTLY` takes SHARE UPDATE EXCLUSIVE;
   `DROP TRIGGER` takes SHARE ROW EXCLUSIVE.** Neither lock mode is stated in
   the PG 16 docs (DROP INDEX CONCURRENTLY is documented only as not locking
   out DML and waiting for conflicting transactions; only CREATE TRIGGER is
   listed under SHARE ROW EXCLUSIVE). Removed; the skill states only the
   documented behaviour. https://www.postgresql.org/docs/16/sql-dropindex.html,
   https://www.postgresql.org/docs/16/explicit-locking.html
6. **safe-ecto-migrations README: FK validate example uses
   `VALIDATE CONSTRAINT group_id_fkey`.** Ecto's default name is
   `"#{table}_#{column}_fkey"`, i.e. `posts_group_id_fkey`; the upstream
   example would fail. Corrected. https://ecto-sql.hexdocs.pm/Ecto.Migration.html
   (`references/2`, `:name`)
7. **safe-ecto-migrations README: adding a column with a static default is
   "BAD" and should be two migrations.** On PG 11+ a non-volatile default is
   stored in metadata with no rewrite (the README notes this but keeps the
   two-step as the recipe). The skill uses the single `add ..., default:`
   form and keeps the two-step only for volatile defaults.
   https://www.postgresql.org/docs/16/sql-altertable.html (Notes)
8. **Ecto docs and safe-ecto README: `SET lock_timeout` (session) inside
   `after_begin`.** A session `SET` in a committed transaction persists for the
   rest of the session, i.e. on the pooled connection. The skill uses
   `SET LOCAL`, which ends with the transaction (Anatomy.md already did).
   https://www.postgresql.org/docs/16/sql-set.html,
   https://ecto-sql.hexdocs.pm/Ecto.Migration.html (Transaction Callbacks)
9. **safe-ecto-migrations Backfilling.md: keyset cursor taken from
   `List.first(Enum.sort(results))`.** That is the smallest id of the batch,
   not the largest; the next page should start after the largest. It still
   terminates in the deterministic case only because the `IS NULL` filter
   excludes updated rows. The skill's SQL says to continue from the largest id.
   (Logic error; keyset pagination as described in the upstream's own text.)
10. **safe-ecto-migrations Anatomy.md: SHARE UPDATE EXCLUSIVE on
    `schema_migrations` means "you cannot write to it".** SHARE UPDATE
    EXCLUSIVE does not conflict with ROW EXCLUSIVE; it is self-conflicting,
    which is what serialises migrators. Not carried into the skill.
    https://www.postgresql.org/docs/16/explicit-locking.html
11. **safe-ecto-migrations README: migration lock always "uses another
    transaction".** True only for the default `:table_lock`;
    `:pg_advisory_lock` (ecto_sql 3.9+) does not and allows concurrent index
    builds without `@disable_migration_lock`. Stated conditionally.
    https://ecto-sql.hexdocs.pm/Ecto.Adapters.Postgres.html
12. **supabase: FK index example uses plain `CREATE INDEX`.** On a live table
    that blocks writes for the build; the skill says to build it
    concurrently in its own migration.
    https://www.postgresql.org/docs/16/sql-createindex.html

Verified and kept (primary docs): the lock table in section 2
(explicit-locking, sql-altertable, sql-createindex, sql-createtable,
sql-dropindex for 16); fast non-volatile defaults; SET NOT NULL scan skipped
by a valid CHECK not dropped in the same command; binary-coercible type
changes and the 9.2 varchar/numeric relaxations
(https://www.postgresql.org/docs/release/9.2.0/); concurrent build behaviour,
INVALID leftovers, one concurrent build per table, early uniqueness
enforcement, no transaction block; `lock_timeout` semantics
(https://www.postgresql.org/docs/16/runtime-config-client.html); Ecto's
callbacks skipped without a DDL transaction, `validate:` options,
`modify/3` warning, `migration_module` generator config
(https://ecto-sql.hexdocs.pm/Mix.Tasks.Ecto.Gen.Migration.html), Migrator
logging options (https://ecto-sql.hexdocs.pm/Ecto.Migrator.html). Pages
checked at ecto_sql v3.15.0.

## Suspicious upstream content

- supabase/agent-skills `SKILL.md`: the frontmatter description is written to
  make an agent load it for almost any database task ("Load this skill BEFORE
  writing or changing anything that lives in a Postgres database ... even for
  a one-column change or a single query"). An over-broad trigger aimed at
  agents; not copied. No runtime fetches, scripts or telemetry in the files
  read.
- timescale/pg-aiguide: the skill text promotes two named commercial
  products (database forking, traffic mirroring) with links. The repo root
  also ships an MCP server, plugin manifests (`.claude-plugin`,
  `.cursor-plugin`, `mcp.json`) and its own `CLAUDE.md`; none were read or
  used, and nothing from them is referenced by the skill. No instruction in
  the files read told an agent to fetch or run anything.
- fly-apps/safe-ecto-migrations: none found.

## Quality note

Strong: the lock table and every recipe were re-derived from the PostgreSQL 16
and ecto_sql docs; the old-code-on-new-schema test is first, which is the part
generic Postgres guides miss for rolling deploys; Ecto-specific traps
(`modify/3`, FK naming, callbacks skipped without a transaction, migration
lock modes) are covered.

Thin: lock-queue pile-up (an ACCESS EXCLUSIVE waiter blocking later readers)
is standard Postgres behaviour but is not stated in so many words on the
explicit-locking page; backfill guidance is one SQL statement, not a full
runner; no `statement_timeout` advice; enum (`ALTER TYPE ... ADD VALUE`),
partitioned tables and triggers are not covered.

A specialist should double-check: (a) that `modify/3` always emits
`ALTER COLUMN ... TYPE` in the ecto_sql version in use (the docs only warn it
"can" lock); (b) the concurrent-index-without-advisory-lock advice on two
booting nodes (`create_if_not_exists` plus a possible failed boot on a
duplicate `schema_migrations` insert) against how the host actually boots;
(c) that `ADD COLUMN ... NOT NULL DEFAULT <constant>` stays rewrite-free and
scan-free on the host's PG version; (d) the effect of `lock_timeout` on a
concurrent index build (its waits are lock waits; the skill sets no timeout
there).

## Specialist pass (2026-12-02)

Checked by experiment on a scratch database. The only local server was
PostgreSQL 18.6, not 16; every claim below that was run is marked [PG18 run],
and the PG 16 docs say the same unless noted. Ecto facts were read in the
ecto_sql 3.13.5 source and its generated SQL observed by running the skill's
migrations with ecto_sql 3.13.5 / postgrex 0.22.4 against the scratch database.

- Lock table: every row re-checked with the skill's own `pg_locks` method
  (BEGIN, statement, read `pg_locks`, ROLLBACK) [PG18 run]. Additions:
  `ADD CONSTRAINT ... UNIQUE USING INDEX` takes ACCESS EXCLUSIVE (it was
  described only as "brief"); a validated `ADD FOREIGN KEY` also takes ROW
  SHARE on the referenced table; `CREATE TABLE ... REFERENCES` holds SHARE ROW
  EXCLUSIVE on the parent until commit (seen held across a 2 s sleep).
- Corrected: `fragment("now()")` was listed as a volatile, rewriting default.
  `now()` is STABLE (`pg_proc.provolatile = 's'`) and adding a column with it
  kept the relfilenode on a 2M-row table (0.3 ms); `clock_timestamp()` and
  `gen_random_uuid()` are VOLATILE and rewrote it (DEBUG `rewriting table`,
  new relfilenode, 1.9 s and 3.1 s) [PG18 run]. docs/16/sql-altertable.html
  (Notes: volatile defaults).
- `ADD COLUMN ... NOT NULL DEFAULT false`: no rewrite, no scan (1.6 ms on 2M
  rows, no DEBUG message) [PG18 run].
- `SET NOT NULL` alone logged `verifying table` (204 ms scan); after a
  validated `CHECK (active IS NOT NULL)` it logged `existing constraints on
  column ... are sufficient to prove that it does not contain nulls` (0.2 ms)
  [PG18 run]. docs/16/sql-altertable.html (SET NOT NULL).
- Added: `lock_timeout` cancels a `CREATE INDEX CONCURRENTLY` that is waiting
  on an older transaction (`canceling statement due to lock timeout`) and
  leaves an INVALID index; `CREATE INDEX CONCURRENTLY IF NOT EXISTS` then
  prints "already exists, skipping" and leaves it INVALID [PG18 run]. That index
  had failed before it was marked ready, so it did not grow on writes; the
  docs say an invalid index that reached that phase still has update overhead,
  hence "may still slow writes". docs/16/sql-createindex.html.
- A concurrent build's own lock was observed from a second session:
  SHARE UPDATE EXCLUSIVE granted, then waiting on the older writer's
  virtualxid; an INSERT on the table succeeded meanwhile [PG18 run].
- Corrected the unique recipe: `USING INDEX` with another constraint name
  renames the index (NOTICE seen); Ecto's `unique_constraint/3` default name
  is the index name, so the skill keeps the index's name (tested: no rename).
- Ecto's `alter table(:posts), do: add(:group_id, references(..., validate:
  false))` emits one `ALTER TABLE ... ADD COLUMN ..., ADD CONSTRAINT ... NOT
  VALID`: ACCESS EXCLUSIVE on posts, SHARE ROW EXCLUSIVE on groups. Said so.
- `modify/3` always emits `ALTER COLUMN ... TYPE` (ecto_sql 3.13.5
  `lib/ecto/adapters/postgres/connection.ex`, `column_change/2`): settled.
- `after_begin/0` runs when `repo.in_transaction?()` (runner.ex
  `perform_operation/3`), so it also runs inside the `:table_lock` wrapper.
- `:pg_advisory_lock` needs a session-mode connection: ecto_sql 3.13.5
  `Ecto.Adapters.Postgres` moduledoc (PgBouncer in other pool modes).
- Backfill: the keyset SQL now returns `max(id)` from a CTE; run as a loop of
  separate transactions on 25,000 rows it finished in 22 batches with no
  nulls left and the `true` rows untouched; on 2M rows the plan is a nested
  loop on the primary key [PG18 run].
- Added the section "Never take a weaker lock on a table, then a stronger one":
  experiment transcript in FINAL-REVIEW.md. Postgres aborted the second
  waiter immediately (early deadlock detection) even with `deadlock_timeout`
  10 s and `lock_timeout` 1 s, so the text says "at once" and does not credit
  `lock_timeout`; which side is aborted depends on who asked second (seen
  both ways).
- Not confirmed on 16: none of the above depends on a PG 17/18 change, but it
  was not re-run on a 16 server. PG 18 also records NOT NULL as catalogued
  constraints (`posts_flag_not_null`), which does not change the recipes.

## Review fixes (2026-12-02)

- NOT NULL recipe: before step 1, give the column a default or confirm no
  running release writes NULL to it. An unvalidated CHECK applies to new
  writes at once (PG 16 sql-altertable, NOT VALID), so the old release's
  NULL writes would fail. Ecto omits nil fields on insert
  (`Ecto.Changeset.Relation.surface_changes/3`, ecto 3.13.6: only non-nil
  struct values are surfaced), so a column default covers old inserts that
  do not set the field.
- Section 5: a role's `statement_timeout` applies to migrations; set it per
  migration. PG 16 runtime-config-client ("A value of zero (the default)
  disables the timeout"), sql-set ("Issuing this outside of a transaction
  block emits a warning and otherwise has no effect"). [PG18 run] a
  database-level `statement_timeout = '100ms'` cancelled `CREATE INDEX
  CONCURRENTLY` on 2M rows and left the index `indisvalid = false`; `SET
  statement_timeout = 0`, the build, `RESET` in one session built it valid
  and the session's value returned to 100ms; `SET LOCAL` outside a
  transaction warned and left 100ms. Ecto (ecto_sql 3.13.5 source,
  `Ecto.Migrator.run_maybe_in_transaction/5` calls the migration bare when
  `@disable_ddl_transaction`, in a `Task`, with no checkout), so separate
  statements may take different pooled connections. Run with ecto_sql: a
  `@disable_ddl_transaction` migration doing the build with `repo().query!`
  inside `repo().checkout/1` between `SET statement_timeout TO 0` and
  `RESET` (in `after`) succeeded under the 100ms default; the same build as
  a plain `execute/1` was cancelled and left INVALID; the pool's sessions
  still showed 100ms afterwards.
- Lines kept to 180 by dropping the blank line after each `##` heading and
  one before a code fence (rendering unchanged), and by re-wrapping the edited
  paragraph; no other word changed.

## Review fixes, second pass (2026-12-02)

- NOT NULL precondition made exact: a default covers only writes that omit
  the column (Ecto leaves nil fields out of an insert, as above); an
  explicit NULL (an update setting the field to nil, `insert_all` with a
  nil value) is still sent and still rejected by the CHECK, so the skill
  also asks to confirm no running release writes NULL explicitly.
- The checkout recipe belongs in `up/0` and `down/0`, never `change/0`. Run
  with ecto_sql: a `change/0` holding a direct `repo().query!` (an INSERT
  into a log table) ran once on the way up and once more on rollback (1
  row, then 2): a direct query is not a command Ecto can reverse.
- Two blank lines before code fences that follow a paragraph dropped to stay
  at 180 lines (rendering unchanged).

## Changes (library 0.6.2, 2026-12-03)

Written from the maintainers' practice; no third-party text.

- The same exception in "Before you hand it over": with expand-only
  migrations and a no-op down, the previous release's code running
  against the migrated copy replaces "up, down, up".
