# Changelog

Newest first. A release names the library's version (`mix.exs`,
`Workshop.version/0`); the database's version is the migration version
(`Workshop.Migration.current_version/0`, docs/host.md, "The migration").

## 0.2.0

Safer migrations for a host's database. No new migration version: a
database at v8 stays exactly as it is, and `up(version: 8)` over it only
reads the catalog.

- **`Workshop.Migration.adopt/1`.** A host whose Workshop tables were made
  by its own migrations, before this library, adopts them as version 1:
  the catalog is checked against v1's shape (tables, columns, constraints,
  indexes, `users.workshop_role` and its check) and, when it matches, the
  version is recorded and nothing else is touched. When it does not, it
  raises `Workshop.Migration.ShapeError` with what differs, table by
  table, and changes nothing. `up/1` now refuses such tables until they
  are adopted. `stamp/1` stays, unchecked, for experts.
- **`down/1` keeps data.** It refuses (`Workshop.Migration.DataError`,
  naming each table and its row count, changing nothing) to drop a table
  holding rows or a column holding values, any account's
  `users.workshop_role` among them, unless passed `drop_data: true`. The
  docs' host migration is now `def down, do: :ok`.
- **Least contact with `users`.** v1 reads the catalog before any
  statement on `users`: when the role column and its check are there it
  issues none; when they are missing it adds both in one statement. A
  call that goes on to v2 no longer makes the one-owner index only for v2
  to drop it. Nothing writes a row outside the Workshop's tables; a test
  captures every statement and holds the list of those naming `users`.
- **`lock_timeout:`** (default `"5s"`) on `up/1`, `adopt/1` and `down/1`,
  set with `SET LOCAL`: a lock that cannot be had fails the migration
  whole. A call outside the migration's transaction is refused.
- **`bin/workshop`**: an optional `WORKSHOP_DEFAULT_URL`, used only when
  neither the environment nor `workshop.env` names a URL.
- `Workshop.version/0`; this changelog; docs: "Adopting tables you
  already have" and "What the migrations touch outside workshop_*" in
  docs/host.md, and the rows of v6 and v7 in docs/workshop.md.

## 0.1.0

The library as first released, with migration versions 1 to 8:

- **v8**: personal pins (`workshop_pins`).
- **v7**: my agent: online presence, a person's routing choice, members'
  requests for an agent, the agent events behind the owners' bells, whom
  a person's message was routed to, and moving a thread between agents.
- **v6**: reaction notes (`workshop_reads.reactions_seen_at`).
- **v5**: several agents: builders minted for one person, who own the
  threads that person starts, and handovers to the deployer.
- **v4**: thread names (`workshop_threads.named`: a person's name wins).
- **v3**: people to people: asides the agent never reads, tags and
  reactions.
- **v2**: any number of owners (v1's one-owner index dropped).
- **v1**: `users.workshop_role`, threads, messages, cards and their
  answers, images, read marks and releases.
