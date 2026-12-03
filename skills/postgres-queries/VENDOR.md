# Vendor notes: postgres-queries

## Sources

### 1. supabase/agent-skills

- Repository: https://github.com/supabase/agent-skills
- Path: `skills/supabase-postgres-best-practices/` (`SKILL.md`, `references/`)
- Commit: `c9be0e931b7930f7d02126d04774d904c381e7d7`
- Licence: MIT (repository root `LICENSE`)
- Copyright line, from the LICENSE text read at that commit:
  `Copyright (c) 2026 Supabase`

Files read in full: `SKILL.md`, `references/_sections.md`,
`query-composite-indexes.md`, `query-covering-indexes.md`,
`query-index-types.md`, `query-missing-indexes.md`, `query-partial-indexes.md`,
`data-n-plus-one.md`, `data-pagination.md`, `conn-idle-timeout.md`,
`conn-limits.md`, `conn-pooling.md`, `conn-prepared-statements.md`,
`monitor-explain-analyze.md`, `lock-short-transactions.md`,
`schema-foreign-key-indexes.md`. Also skimmed at the repo root, for the
suspicious-content check only: `.mcp.json`, `AGENTS.md`.

What was taken: ideas only, restated in new wording with new examples. The
topic list (equality-before-range column order, partial and covering indexes,
batching instead of N+1, keyset instead of OFFSET, EXPLAIN ANALYZE with
BUFFERS, short transactions, statement_timeout,
idle_in_transaction_session_timeout, foreign-key indexes) follows upstream. No
sentence or code block was copied verbatim. The closest resemblances are
generic SQL idioms (`CREATE INDEX ... (a, b)`, `INCLUDE (...)`,
`(a, id) > ($1, $2)`) that appear in the PostgreSQL manual itself.

What was dropped, and why:
- RLS, security/privileges, Supabase pooler (Supavisor, ports 5432/6543),
  dashboard and Supabase doc links: out of scope or vendor specific.
- Index types beyond B-tree (GIN, GiST, BRIN, hash), JSONB, full-text search:
  out of scope for this skill; the hash and BRIN claims were also unsupported
  (see Corrections).
- `conn-limits.md` memory formula and `work_mem` advice: unsupported numbers
  and server tuning, not query writing.
- `conn-pooling.md` PgBouncer pool modes and the `(cores * 2) + spindles`
  formula: an external pooler is not part of the target stack; the formula is
  a heuristic with no primary source.
- `conn-prepared-statements.md`: only relevant behind a transaction-mode
  external pooler (Postgrex's `prepare: :unnamed` covers it); not query work.
- Schema, partitioning, locking (advisory, SKIP LOCKED, deadlocks), upserts,
  batch inserts, vacuum, pg_stat_statements: belong to other skills.
- Every "Nx faster" impact figure: no primary source.

Added from primary docs (not in upstream): EXPLAIN reading rules (per-loop
times, LIMIT display, toy tables), expression indexes, partial-index parameter
caveat, visibility map caveat for index-only scans, counting and `reltuples`,
SET LOCAL semantics, all Ecto/DBConnection material, max_connections
arithmetic across machines.

### 2. Primary documentation (fact-checking and Ecto material)

Not vendored; consulted only. PostgreSQL 16 manual (PostgreSQL Licence) and
the hexdocs pages of Ecto v3.15.0, Ecto SQL v3.15.0, DBConnection v2.10.3 and
Postgrex v0.23.0 (all Apache-2.0). Nothing was copied from them beyond
identifiers, option names and default values, which are facts.

## Licence of SKILL.md

SKILL.md copies no upstream wording, so the MIT notice is not strictly
required. It is derived in idea and structure from an MIT-licensed work, so as
a courtesy the upstream licence travels in `LICENSE-upstream.txt`. SKILL.md may
be redistributed under the library's own licence; keep this notice with it:

> Portions of this skill are adapted from supabase/agent-skills
> (skills/supabase-postgres-best-practices, commit c9be0e9),
> Copyright (c) 2026 Supabase, licensed under the MIT License; see
> LICENSE-upstream.txt.

## Corrections

1. "Composite index does NOT work for `WHERE created_at > ...` (leftmost
   prefix rule)" (`query-composite-indexes.md`). Overstated for PG 16: the
   index can be used but the whole index must be scanned, so the planner
   usually prefers a seq scan. Restated that way.
   https://www.postgresql.org/docs/16/indexes-multicolumn.html
2. "Composite index is more efficient than separate indexes" stated as a rule.
   The manual presents it as a trade-off (bitmap combination, query mix, write
   cost). Softened to "usually".
   https://www.postgresql.org/docs/16/indexes-bitmap-scans.html
3. Covering index "skips the table entirely". Only for heap pages marked
   all-visible; included columns never guide the scan; INCLUDE is limited to
   B-tree, GiST and SP-GiST. Added both caveats.
   https://www.postgresql.org/docs/16/indexes-index-only-scans.html
4. Partial indexes: upstream omits that a parameterized predicate never
   matches a partial index (matching is at plan time). Added, plus the
   manual's warning against one partial index per value.
   https://www.postgresql.org/docs/16/indexes-partial.html
5. "Cursor pagination is O(1)" / "same speed as page 1". Not a documented
   claim; it depends on a matching index. Restated as "deep OFFSET pages get
   slower because skipped rows are still computed"; added the unique-order
   requirement for LIMIT. Row comparison semantics (left to right, null
   result) checked; added the same-direction and NOT NULL caveats.
   https://www.postgresql.org/docs/16/queries-limit.html
   https://www.postgresql.org/docs/16/functions-comparisons.html
6. `conn-idle-timeout.md` recommends `idle_session_timeout = '10min'` and
   `ALTER SYSTEM` for both idle timeouts. The manual warns against enforcing
   `idle_session_timeout` through pooling layers, and an Ecto pool holds idle
   connections deliberately; reversed to "do not set it for the app role".
   https://www.postgresql.org/docs/16/runtime-config-client.html
7. `lock-short-transactions.md` labels `set local statement_timeout` as
   "per-session" and shows a global `set statement_timeout` without warning.
   `SET LOCAL` is per transaction and has no effect outside one; the manual
   advises against setting statement_timeout in postgresql.conf. Corrected.
   https://www.postgresql.org/docs/16/sql-set.html
   https://www.postgresql.org/docs/16/runtime-config-client.html
8. `conn-limits.md` "each connection uses 1-3MB", "5MB per connection"
   formula, "100-200 is better", `work_mem * max_connections <= 25% RAM`.
   No primary source; dropped. Kept only the documented `max_connections`
   default and the reserved slots (`reserved_connections` is new in 16).
   https://www.postgresql.org/docs/16/runtime-config-connection.html
9. `query-index-types.md`: hash "slightly faster than B-tree", BRIN "10-100x
   smaller". Unsupported numbers; dropped with the section.
   https://www.postgresql.org/docs/16/indexes-types.html
10. All impact figures ("100-1000x", "5-10x", "2-5x", "10-100x fewer round
    trips", "3-5x throughput", "30-50% of connection slots"): unsupported,
    dropped.
11. `monitor-explain-analyze.md` "Buffers: read >> hit = needs more memory",
    "Sort Method: external merge = work_mem too low", "Seq Scan on large
    tables = missing index": heuristics stated as rules. Kept only what the
    manual says (Buffers locate I/O; Rows Removed by Filter) and softened the
    seq-scan reading. Added the ANALYZE-executes warning with BEGIN/ROLLBACK
    (upstream says it executes but never warns about writes).
    https://www.postgresql.org/docs/16/using-explain.html
12. `data-n-plus-one.md` is ORM-agnostic. Replaced with Ecto behaviour: no
    lazy loading (`NotLoaded`), separate vs join preloads, preload `limit`
    applies to the whole preload, parallel preloads outside transactions.
    https://hexdocs.pm/ecto/Ecto.html
    https://hexdocs.pm/ecto/Ecto.Query.html
    https://hexdocs.pm/ecto/Ecto.Repo.html
13. Pool facts verified: `queue_target` 50 ms, `queue_interval` 2000 ms,
    doubling then dropping; DBConnection `:timeout` 15000 ms; Repo
    `:timeout` 15000 ms; `Repo.stream` only inside a transaction;
    `transaction/2` deprecated in favour of `transact/2` in Ecto 3.15 docs;
    `explain/4` `wrap_in_transaction` default true; concurrent index
    migration attributes. The pool_size default was not stated, since
    DBConnection's own default (1) differs from what Ecto projects configure.
    https://hexdocs.pm/db_connection/DBConnection.html
    https://hexdocs.pm/ecto_sql/Ecto.Adapters.SQL.html
    https://hexdocs.pm/ecto_sql/Ecto.Migration.html
14. `count(*)` cost and `reltuples` semantics verified (`-1` when never
    analyzed, refreshed only by VACUUM/ANALYZE/some DDL).
    https://www.postgresql.org/docs/16/functions-aggregate.html
    https://www.postgresql.org/docs/16/catalog-pg-class.html
15. Sequence increments survive a rollback: added to the EXPLAIN ANALYZE
    warning. https://www.postgresql.org/docs/16/functions-sequence.html

## Suspicious upstream content

Nothing hostile found in the files read. Notes:
- Repo root `.mcp.json` declares a remote MCP server
  (`https://mcp.supabase.com/mcp?features=docs`). Outside the skill folder; it
  would connect an agent that opens the repo to a vendor endpoint. Not carried.
- Repo `AGENTS.md`/`CLAUDE.md` tell agents to run `pnpm install` and
  `pnpm test` (contributor workflow; it also leaks a contributor's local
  path). Not followed, not carried.
- The upstream SKILL.md description is very broad ("Load this skill BEFORE
  writing or changing anything that lives in a Postgres database ... even for
  a one-column change"), an over-triggering pattern. This skill's description
  is narrow on purpose.
- Upstream links to vendor docs as "references"; no runtime fetches, scripts,
  hooks or telemetry inside the skill folder.

## Quality note

Strong: EXPLAIN reading, index matching (multicolumn, partial, expression,
covering), keyset pagination, counting, timeouts: each line was checked
against the PG 16 manual. Ecto preload and pool behaviour checked against
current hexdocs (Ecto/Ecto SQL 3.15, DBConnection 2.10).

Thin or judgement calls a specialist should double-check:
- "Keep the server statement_timeout at or below Ecto's `:timeout`" is advice,
  not a documented rule.
- Whether a row-comparison keyset predicate becomes an `Index Cond` was not
  verified in the docs; the skill tells the reader to confirm it in the plan.
- `Repo.transact/2` vs `Repo.transaction/2` depends on the Ecto version in
  use; the exact version that introduced `transact/2` was not verified.
- The `fragment("(?, ?) > (?, ?)", ...)` Ecto snippet and the other Elixir
  snippets were written from the docs, not compiled.
- PostgreSQL 18 skip scan changes the multicolumn "leading column" story; not
  covered, since the target is 16.
- SKILL.md is 199 lines, a little over the ~180 target; mostly code blocks.

## Specialist pass (2026-12-02)

Every SQL example was run on a scratch database (local server PostgreSQL 18.6,
not 16) with 300k-400k rows; Ecto snippets were compiled against ecto 3.13.6.

- Multicolumn `(status, created_at)`: equality plus range is a single
  `Index Cond` on both columns; the leading column alone is an index scan.
  `created_at` alone used the index on PG 18 (skip scan, "Index Searches");
  on PG 16 the docs say the whole index must be scanned. Text now says so.
- Corrected the partial-index rule: a parameter does match in a custom plan
  (`PREPARE q(text) ... EXECUTE q('queued')` used the partial index) and does
  not in a generic plan (`plan_cache_mode = force_generic_plan`: seq scan).
  docs/16/indexes-partial.html states the plan-time rule; docs/16/sql-prepare.html
  (custom vs generic plans). Text: write the literal.
- Covering index: `Heap Fetches: 0` after VACUUM, 160 after updating the
  rows: confirms the visibility-map caveat.
- Keyset: `ROW(inserted_at, id) > ROW(...)` is an `Index Cond` (index-only
  scan), and all-DESC with `<` is a backward index scan. `(1, NULL) > (1, 5)`
  is NULL: confirms the NOT NULL caveat.
- `reltuples` is -1 for a never-analyzed table; a rolled-back
  `EXPLAIN ANALYZE INSERT` still advanced the sequence; `SET LOCAL` outside a
  transaction gives `WARNING: SET LOCAL can only be used in transaction
  blocks` and no change; `superuser_reserved_connections` 3,
  `reserved_connections` 0.
- `Ecto.Adapters.SQL.explain/4` `wrap_in_transaction` default true (ecto_sql
  3.13.5 source); DBConnection queue_target/interval doubling then dropping
  (db_connection 2.10.2 moduledoc); `Repo.transact/2` present in ecto 3.13.6.
- The preload, join-preload and `fragment` keyset snippets compiled against
  ecto 3.13.6 (`Ecto.Query` macros; no database).
- Still advice, not documented: "server statement_timeout at or below Ecto's
  `:timeout`".

## Review fixes (2026-12-02)

- Section 6: one sentence that migrations and operator tasks set their own
  limit for their session, with a cross-reference to postgres-migrations
  (where the reasons and the recipe are, with their sources).
- Section 7 re-checked: `queue_target` 50 ms and `queue_interval` 2000 ms are
  DBConnection's defaults (db_connection 2.10.2 source,
  `DBConnection.ConnectionPool`: `@queue_target 50`, `@queue_interval 2000`;
  moduledoc "Queue config"). No change.
- One blank line after a heading dropped to stay at 180 lines.
