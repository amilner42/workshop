---
name: postgres-queries
description: Use when a PostgreSQL or Ecto query is slow or about to run on a large table - reading EXPLAIN, choosing an index, fixing N+1 loads, keyset pagination, counting, statement timeouts, Ecto pool sizing. Not for migrations, locking or schema design (see skill:postgres-migrations).
---

# Postgres queries (PostgreSQL 16, Ecto)

Order of work: know the query's shape, read its plan, then change the index or
the query. Never add an index on a guess.

## 1. Read the plan first

`EXPLAIN` shows estimates; `EXPLAIN (ANALYZE, BUFFERS)` executes the statement
and shows real numbers. For a write, roll it back:

```sql
BEGIN;
EXPLAIN (ANALYZE, BUFFERS) UPDATE orders SET status = 'paid' WHERE id = 42;
ROLLBACK;
```

From Ecto, `Ecto.Adapters.SQL.explain(Repo, :update_all, query, analyze: true)`
rolls back by default (`wrap_in_transaction: true`). Neither undoes sequence
increments or a trigger's effects outside the database.

Reading it:
- `cost` is in planner units, not ms; `actual time` and `rows` are per loop:
  multiply by `loops`.
- Estimated rows far from actual rows often means stale statistics: run
  `ANALYZE tablename` and re-read before adding an index.
- `Seq Scan` with a large `Rows Removed by Filter` on a big table usually means
  no usable index; on a small table a seq scan is often right.
- Under a `Limit`, child estimates are shown as if run to completion.
- A plan from a near-empty dev database does not predict production.

## 2. Make the index match the query

Multicolumn B-tree: equality columns first, then one range or sort column.
Equality on leading columns plus an inequality on the next column narrow the
scan; conditions on later columns are only checked inside the index.

```sql
-- WHERE status = 'pending' AND created_at > $1 ORDER BY created_at
CREATE INDEX orders_status_created_at_idx ON orders (status, created_at);
```

This serves `status = ...` with or without the `created_at` condition. On PG 16
a query on `created_at` alone must scan the whole index (PG 18 can skip-scan),
so give a common query of that shape its own index. Separate indexes combine
only by a bitmap scan, which loses the ordering.

Partial index, when queries always carry the same constant filter:

```sql
CREATE INDEX jobs_queued_run_at_idx ON jobs (run_at) WHERE state = 'queued';
-- used by: WHERE state = 'queued' AND run_at <= now()
```

The query's WHERE must imply the predicate, written the same way. Matching is
at plan time: a parameter (`state = $1`, a pinned `^state` in Ecto) matches only
in a custom plan, and a prepared statement may switch to a generic plan that
cannot use the index. Write the literal. Do not make one partial index per value
of a column; index `(category, col)` instead.

Expression index (`ON users (lower(email))`) serves only queries using the
same expression (`WHERE lower(email) = ...`); every insert and non-HOT update
pays to compute it.

Covering index (`INCLUDE`; B-tree, GiST, SP-GiST) to allow an index-only scan:

```sql
CREATE INDEX orders_customer_idx ON orders (customer_id) INCLUDE (total);
-- SELECT customer_id, total FROM orders WHERE customer_id = $1
```

Included columns never guide the search. The heap is skipped only for pages
marked all-visible, so it pays off on slowly changing tables; check
`Heap Fetches` in the plan. Keep included columns narrow.

Foreign keys: Postgres does not index the referencing column. Index it when you
join or filter on it, or delete or update parent rows. On a live table build
every index concurrently (the skill:postgres-migrations skill has the recipe).

## 3. No N+1 in Ecto

Ecto does not lazy load. An association not preloaded is
`%Ecto.Association.NotLoaded{}`, so N+1 appears as a query per item: look for
`Repo.get`, `Repo.one`, `Repo.all` or `Repo.preload` inside `Enum.map`,
comprehensions and per-item helpers.

```elixir
# Wrong: one query per post
Enum.map(posts, fn p -> Repo.all(from c in Comment, where: c.post_id == ^p.id) end)

# Separate preload query: two queries total
Repo.all(from p in Post, preload: [:comments])

# Ordered or filtered children
recent = from c in Comment, order_by: [desc: c.inserted_at]
Repo.all(from p in Post, preload: [comments: ^recent])

# Join preload: one query; use when you already join to filter on the child
Repo.all(from p in Post, join: c in assoc(p, :comments),
  where: c.flagged, preload: [comments: c])
```

With ids already in hand, one query: `where: c.post_id in ^post_ids`.

Prefer the separate preload for has_many: a join repeats the parent's columns
on every child row. `limit`/`offset` in a preload query apply to the whole
preload, not per parent; per-parent top-N needs a window function
(`row_number() OVER (PARTITION BY post_id ...)`). Outside a transaction,
multiple preloads may run in parallel, each on its own connection.

## 4. Paginate by key, not OFFSET

Rows skipped by `OFFSET` are still computed, so deep pages get slower, and
inserts between requests shift pages. Use keyset pagination:

```sql
CREATE INDEX posts_inserted_id_idx ON posts (inserted_at, id);
SELECT * FROM posts
WHERE (inserted_at, id) > ($1, $2)     -- last row of the previous page
ORDER BY inserted_at, id LIMIT 20;
```

```elixir
from p in Post,
  where: fragment("(?, ?) > (?, ?)", p.inserted_at, p.id, ^last_at, ^last_id),
  order_by: [asc: p.inserted_at, asc: p.id], limit: 20
```

Include a unique tie-breaker (`id`) in ORDER BY and the cursor. A row
comparison needs every sort column in the same direction (all-`DESC` uses `<`)
and NOT NULL columns (a null makes it null). It should show as an `Index Cond`.
OFFSET is fine for short, shallow lists.

## 5. Count carefully

`count(*)` over a whole table scans the whole table or a whole index.
- "Any rows?": `Repo.exists?(query)`, not `count > 0`.
- Exact count of a filtered, indexed subset: fine; check the plan.
- "100+ results": count a capped subquery (`LIMIT 101`).
- Rough total of a big table, shown as approximate:
  `SELECT reltuples::bigint FROM pg_class WHERE oid = 'public.events'::regclass`
  (refreshed only by VACUUM, ANALYZE and some DDL; `-1` if never analyzed).

## 6. Bound every statement

`statement_timeout` aborts a statement after the limit (no unit = ms; default
0, off). Set it per role or per transaction, not in `postgresql.conf`.

```sql
ALTER ROLE app_user SET statement_timeout = '15s';
SET LOCAL statement_timeout = '60s';   -- one known-slow query, in a transaction
```

Migrations and operator tasks run as that role too: they set their own limit
for their session (skill:postgres-migrations).

`SET LOCAL` outside a transaction only warns and does nothing: in Ecto run it
with `Repo.query!` inside the transaction. Ecto's `:timeout` (default 15000 ms)
is client side; a server limit at or below it stops the database work too.
Set `idle_in_transaction_session_timeout` (idle open transactions hold locks
and block vacuum), not `idle_session_timeout`: the pool keeps idle connections
on purpose.

## 7. Connection pool basics
- Every app node opens `pool_size` connections per repo. Total = nodes x (sum
  of all pool sizes) + migrations, consoles and other clients; keep it under
  `max_connections` minus `superuser_reserved_connections` (default 3) and
  `reserved_connections`.
- `queue_target` (default 50 ms), `queue_interval` (default 2000 ms): when
  checkouts wait past the target for a whole interval, the pool doubles the
  target, then drops requests with `DBConnection.ConnectionError`. That means
  saturation: find what holds connections before raising `pool_size`.
- A connection is held for all of `Repo.transact/2` (`Repo.transaction/2` on
  older Ecto), `Repo.checkout/2`, and a `Repo.stream/2` enumeration (which
  must run inside a transaction). Do slow work (HTTP, sleeps) first, then a
  short transaction to write; for slow per-row work, use keyset batches.
