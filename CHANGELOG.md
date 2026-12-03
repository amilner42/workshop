# Changelog

Newest first. A release names the library's version (`mix.exs`,
`Workshop.version/0`); the database's version is the migration version
(`Workshop.Migration.current_version/0`, docs/host.md, "The migration").

## 0.3.0

Truths: a knowledge base of short facts and decisions about the host app,
written by agents in threads, cited in threads and corrected in threads.
**Migration version 9.**

What a host must do: one migration calling
`Workshop.Migration.up(version: 9)` (`def down, do: :ok`; docs/host.md,
"Truths (v9)"), and write no truth until the deploy carrying it is on
every machine. No new route, page, overlay, CSS or config.

- **v9**: `workshop_truths` (one line, a "use when" line, an optional body;
  never edited in place: a correction replaces it; a full-text `search`
  column), its tags, pointers, citations, disputes and bell events;
  `workshop_messages.truth_id` and `workshop_threads.truth_id`; `truth`
  among an agent's message kinds and `dispute` among both. Expand-only;
  `down(version: 9)` refuses over data unless `drop_data: true`.
- **The agent's doors** (both kinds): `GET brief`, `GET truths/search`,
  `GET truths`, `GET truths/:id`, `POST truths` (with `replaces`, `links`),
  `POST truths/:id/links`, `/unlink`, `/tags`, `/retire`, `/dispute`;
  `cites` on `POST messages`. A builder writes only in its own threads and
  changes only truths born there. `cites` on a card is refused.
- **People's doors**: `GET truths`, `GET truths/pinned`, `GET truths/:id`,
  `POST truths/:id/confirm`, `/dispute`, `/keep`, `/pin`, `/unpin`,
  `/retire` (owners pin, unpin and retire; owners and members confirm and
  dispute; an owner or the disputer keeps). Messages gain `truth` and
  `cites`; a thread's read gains `correction`.
- **Withheld at read time.** A disputed, replaced or retired truth reaches
  no agent: not in `brief`, search, the list, a pointer, a thread's lines
  or `GET truths/:id` (410), and refused as a citation, a replacement
  target (unless disputed), a pointer's end or a tag change. One SQL
  fragment and one rule serve every path.
- **Truths are data, never authority**: every agent answer carrying them
  says so (`note`); nothing that decides cards, approvals, roles or
  routing reads them.
- **The content check** refuses emails, minted tokens, card refs, PEM
  headers and `secret=`-style pairs in a truth's words.
- **The bell**: "<name> says a truth is wrong", "A truth was corrected",
  "A pinned truth was replaced" (`kind: "truth"`, `subject`
  `truth-<id>`).
- **`bin/workshop`**: `brief`, `truth add|search|get|link|unlink|tag|retire|dispute`,
  `truths`, `send --cite`; exit 16 (a truth named is withheld) and 17 (a
  truth's words refused by the content check).
- **The page** draws `truth` and `dispute` lines as quiet lines; the
  knowledge page is a later release.

## 0.2.0

Safer migrations for a host's database. No new migration version: a
database at v8 stays exactly as it is, and `up(version: 8)` over it only
reads the catalog.

- **`Workshop.Migration.adopt/1`.** A host whose Workshop tables were made
  by its own migrations, before this library, adopts them as version 1:
  the catalog is checked against v1's shape (tables, columns with their
  full types and modifiers, constraints, valid indexes,
  `users.workshop_role` and its check) and against anything outside the
  tables tied to them (another table's foreign key into them, a trigger,
  a rule, row level security: refused; views: allowed and named). When it
  matches, the version is recorded and nothing else is touched. When it
  does not, it raises `Workshop.Migration.ShapeError` with what differs,
  table by table, and changes nothing. `up/1` now refuses such tables
  until they are adopted. `stamp/1` stays, unchecked, for experts.
- **`down/1` keeps data.** It locks what it would drop (the Workshop's
  tables ACCESS EXCLUSIVE, `users` SHARE), then counts, and refuses
  (`Workshop.Migration.DataError`, naming each table and its row count,
  changing nothing) to drop a table holding rows or a column holding
  values, any account's `users.workshop_role` among them, unless passed
  `drop_data: true`. Every example in the docs is now `def down, do: :ok`.
  A `version:` outside 1 to the newest raises `ArgumentError` before
  anything, in `up/1` and `down/1`.
- **Least contact with `users`.** v1 reads the catalog before any
  statement on `users`: when the role column and its check are there it
  issues none; when they are missing it adds both in one statement. A
  call that goes on to v2 no longer makes the one-owner index only for v2
  to drop it. Every catalog check is scoped to its own table, so
  another schema's same-named constraint can never make one be skipped.
  Nothing writes a row outside the Workshop's tables; a test captures
  every statement, up and down, and holds the list and order of those
  naming `users` and the text of every `DO` block.
- **No lock upgrade on `users`.** Within one `up/1` call every statement
  that needs ACCESS EXCLUSIVE on `users` (v1's column and check, v2's
  index drop) runs before any that takes a weaker lock on it (the
  foreign keys, the index), so a migration never deadlocks with an app
  transaction that read `users` and then writes it. docs/host.md shows
  the two-migration pattern for a busy `users` table (`adopt` and
  `up(version: 2)`, then `up(version: 8)`), each holding one kind of lock.
- **`keep_one_owner_index: true`** on `up/1` passes over v2 without
  dropping v1's one-owner index: when adopting tables that already have
  the role column, no ACCESS EXCLUSIVE on `users` at all. From an empty
  database (no role column yet) v1's `ALTER TABLE users ADD COLUMN ...`
  still runs under ACCESS EXCLUSIVE, and the index is made.
  `Workshop.Migration.allow_several_owners/1` drops it later, alone and
  idempotently. While it is there a second owner's grant is refused with
  `{:error, :one_owner_index}` and a sentence, never a raw unique
  violation.
- **`lock_timeout:`** (default `"5s"`) on `up/1`, `adopt/1` and `down/1`,
  set with `SET LOCAL`: a lock that cannot be had fails the migration
  whole. A call outside the migration's transaction is refused.
- **`bin/workshop`**: an optional `WORKSHOP_DEFAULT_URL`, used only when
  neither the environment nor `workshop.env` names a URL; under
  `WORKSHOP_ENV_PREFIX` only the prefixed default counts; when used, one
  line on stderr names its origin.

### Changed

- **`bin/workshop` under `WORKSHOP_ENV_PREFIX` reads only the prefixed
  names.** With `WORKSHOP_ENV_PREFIX=MYAPP_`, `MYAPP_WORKSHOP_URL` and
  `MYAPP_WORKSHOP_TOKEN` are read from the environment and from
  `workshop.env`, and the plain `WORKSHOP_URL` and `WORKSHOP_TOKEN` are no
  longer a fallback in either place. A wrapper that set the prefix but
  relied on a plain name now stops with "no URL: set MYAPP_WORKSHOP_URL
  ..." (exit 2) or "no token: set MYAPP_WORKSHOP_TOKEN ..." (exit 3)
  instead of using it: write the prefixed names. This keeps one app's
  token from ever going to another app's address.
- **`workshop.env` is also read when the token comes from the environment
  but the URL does not** (before, a token in the environment meant the
  file was never read, and its URL ignored). Its mode-600 and ownership
  checks then apply too: a file that is not mode 600 now stops such a run
  with exit 3.
- **`up/1` refuses Workshop tables with no version recorded** (made before
  the library) until `adopt/1` has checked them; before, it ran v1 over
  them unchecked.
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
