# The host contract

Everything a Phoenix app does to carry the Workshop, and everything the
Workshop assumes of it. The client half documents its own side in
`docs/client.md`.

## What the Workshop assumes

- **Phoenix** (1.7 or later) with a PubSub server, and **Postgres** through
  an Ecto repo.
- **A `users` table** in the `public` schema with:

  | column | type | notes |
  |---|---|---|
  | `id` | `uuid`, primary key | the account id everywhere in the Workshop |
  | `name` | `citext` (or `text`), unique | the username: shown as the author's name, and how the operator tasks find an account (any case) |

  The Workshop's migration adds `users.workshop_role` (`owner`, `member`
  or null, with a check; any number of owners), and its tables reference
  `users(id)`: deleting an account
  keeps its messages (their author becomes null and shows as "Someone")
  and drops its read marks.

  The Workshop reads `users` directly (names, roles, the username lookup)
  and writes only `users.workshop_role`, only through the operator tasks.

## Config

```elixir
config :workshop,
  repo: MyApp.Repo,              # required
  pubsub: MyApp.PubSub,          # required: the endpoint's pubsub_server
  host: MyApp.WorkshopHost,      # required: a Workshop.Host
  path: "/papi/workshop",        # where the API is mounted (default)
  page_path: "/workshop",        # where the host serves the page (the bell's links)
  client_ip_header: nil,         # e.g. "fly-client-ip" behind a proxy that always sets it
  not_found: nil,                # {Mod, :fun}: Mod.fun(conn) answers an unknown address
  build_sha_env: "WORKSHOP_BUILD_SHA", # the env var naming the running build's commit
  public_origin: nil,            # "https://app.example.com": an owner's Telegram links from here
  encryption_secret: nil,        # {Mod, :fun, args}: at least 32 bytes; seals owners' bot tokens
  search_language: "english"     # the docs search's text search configuration
```

`search_language` is how the docs search stems words and which it
ignores (docs/workshop.md, "Searching the docs"): one of Postgres's
built-in configurations (`Workshop.Config.search_languages/0`: simple,
arabic, danish, dutch, english, finnish, french, german, greek,
hungarian, indonesian, irish, italian, lithuanian, nepali, norwegian,
portuguese, romanian, russian, spanish, swedish, tamil, turkish); any
other value raises at the first search. Under `english` a search reads
the stored column; under another every body is parsed per search (fine
to some hundreds of docs).

`public_origin` and `encryption_secret` together turn on the owners'
Telegram ("Telegram", below); without either it is off and nothing is
ever sent.

`path` is read when the router compiles (`workshop_routes/1`) and at
runtime (image URLs, the endpoint's parser): change it, recompile.

**Only in `config/dev.exs`**, never in `config.exs`, `prod.exs` or
`runtime.exs`:

```elixir
config :workshop, dev_agent_token: "dev-only-fake-workshop-token-local-servers-only"
```

A dev server then accepts that token when `WORKSHOP_AGENT_TOKEN` is unset.
Any other environment reads only `WORKSHOP_AGENT_TOKEN`, and with it unset
or shorter than 32 bytes the agent API answers every request as an unknown
address.

Environment at runtime:

| variable | what |
|---|---|
| `WORKSHOP_AGENT_TOKEN` | the deployer's bearer token, at least 32 bytes (`openssl rand -base64 48`). Read on every request: unset it to close the agent API, for every builder too |
| `WORKSHOP_BUILD_SHA` (or the name in `build_sha_env`) | the full commit this build was made from, for the releases page's LIVE tag. Unset: nothing is claimed |

## The behaviour: `Workshop.Host`

Two callbacks, both "who is reading":

```elixir
defmodule MyApp.WorkshopHost do
  @behaviour Workshop.Host

  # The account the request acts for, or nil. nil for a guest AND for any
  # session that must not see the Workshop though it names an account (an
  # admin's read-only "view as", a support session).
  @impl true
  def reader(conn) do
    case conn.assigns[:current_user] do
      %{id: id} -> if conn.assigns[:viewing_as], do: nil, else: id
      _ -> nil
    end
  end

  # The same for a socket, asked at every join, every minute, before every
  # push and when the account's role changes. Read the current truth (a
  # sign-out on that browser since the socket connected answers nil).
  @impl true
  def socket_reader(socket) do
    MyApp.Accounts.current_user_id(socket.assigns.session_token)
  end
end
```

`reader/1` runs before forgery protection and before the body is read, so
it may only use what the router's `before` plugs put on the conn (a
fetched session, the host's auth assigns). Ids are uuid strings.

## The router

At the top level of the router (not inside another `scope`):

```elixir
import Workshop.Router

workshop_routes(
  before: [:fetch_session, MyAppWeb.Plugs.CurrentUser],
  forgery: [:protect_from_forgery]
)
```

- `before`: what `reader/1` needs, run first on the people's doors.
- `forgery`: the host's forgery protection, run after the Workshop's
  door. A stranger is answered as an unknown address before it, never with
  its 403. For a JSON API, a plug that answers a 403 JSON body is usual;
  the client retries on it with a fresh token.

Each entry is an atom (a function plug in the router), a module, or
`{plug, opts}`. This defines the pipelines `:workshop_agent` and
`:workshop_people` and the routes in `docs/workshop.md` ("The API").

The host's own page routes, for the client's addresses, serve the app
shell only to a role-holder:

```elixir
scope "/", MyAppWeb do
  pipe_through :browser
  get "/workshop", PageController, :workshop
  get "/workshop/t/:id", PageController, :workshop
  get "/workshop/releases", PageController, :workshop
  get "/workshop/agent", PageController, :workshop
  get "/workshop/docs", PageController, :workshop
  get "/workshop/docs/:slug", PageController, :workshop
  get "/workshop/docs/:slug/history", PageController, :workshop
  get "/workshop/docs/:slug/edit", PageController, :workshop
  get "/workshop/docs/:slug/v/:n", PageController, :workshop
  # The knowledge base's old addresses (before 0.10.0): the page shows the
  # docs and puts their address in place. Keep them while links to them
  # may be about.
  get "/workshop/knowledge", PageController, :workshop
  get "/workshop/knowledge/:id", PageController, :workshop
  get "/workshop/skills", PageController, :workshop
  get "/workshop/skills/:name", PageController, :workshop
end

def workshop(conn, _params) do
  if Workshop.enter?(MyApp.WorkshopHost.reader(conn)),
    do: render(conn, :app_shell),
    else: raise(Phoenix.Router.NoRouteError, conn: conn, router: MyAppWeb.Router)
end
```

On the page, the host's own client router must hand the Workshop every
URL change under the base, a changed query included (from 0.8.0
`<page_path>/releases?v=<version>` picks a release with the same path):
compare the whole route (`Workshop.Route.fromUrl`), not only the path. If
it compares only the path, a release row changes the address but opens
nothing on a narrow screen.

## The endpoint

The Workshop reads its own bodies, after its door. Replace the endpoint's
`plug Plug.Parsers, ...` with `Workshop.Web.Parsers` and the same options:

```elixir
plug Workshop.Web.Parsers,
  parsers: [:urlencoded, :multipart, :json],
  pass: ["*/*"],
  json_decoder: Phoenix.json_library()
```

It is `Plug.Parsers` for every request outside `path`. If the endpoint
reports errors to a service, scrub the `authorization` header there.

## The socket

One line in the host's socket:

```elixir
channel "workshop:*", Workshop.Channel
```

The client joins `workshop:lobby` and `workshop:<thread id>` on the
host's socket (by default at `/socket`, connected with `{_csrf_token}`
as Phoenix's session-backed sockets are). The channel asks
`socket_reader/1` for the reader; it needs nothing else in the assigns. So
the host's `connect/3` puts there whatever `socket_reader/1` reads: usually
the session's user token from `connect_info: [session: ...]`, read again
on each call so a sign-out ends the joins. Answer nil for a read-only view.

A join by anybody else gets `{:error, %{reason: "unmatched topic"}}`, what
a topic with no channel gets.

The client sends one event up a thread's channel, `typing`
(docs/workshop.md, "Typing"); the channel relays it after asking the rule
again, rate-limited, and stores nothing. The host's socket needs nothing
more for it.

## The migration

```elixir
defmodule MyApp.Repo.Migrations.AddWorkshop do
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 14)
  # Never reverse the Workshop over what people wrote in it.
  def down, do: :ok
end
```

It must run after the migration that makes `users`, inside the
migration's transaction (Ecto's default: never set
`@disable_ddl_transaction` in it). The version reached is recorded as
the comment on `workshop_threads`. A later version of the library is
adopted with a new host migration calling `up(version: N)`.

**Why `def down, do: :ok`.** A rollback of this migration would drop the
Workshop's tables and `users.workshop_role`: every thread, message,
image, card and release, and every account's role. `Workshop.Migration.down/1`
refuses that (it raises `Workshop.Migration.DataError`, naming each
table and its row count, and changes nothing) unless it is passed
`drop_data: true`, but the safe migration is the one with nothing to
refuse. Every example on this page writes `def down, do: :ok`.

**Reversing an empty install (the one exception).** A migration whose
`down` is `Workshop.Migration.down(version: N)` reverses version N and
later, and goes through only while what they made is still empty (a
deploy rolled back before anyone used it); over data it refuses as
above. Write it only in a migration you mean to roll back, for example
while trying the library on a staging copy, never in one that reaches a
database people use.

**Options.** `up/1`, `adopt/1` and `down/1` take `lock_timeout:`
(default `"5s"`; a Postgres interval such as `"500ms"` or `"1min"`, or an
integer of milliseconds; `"0"` waits forever), set with `SET LOCAL
lock_timeout` before their first statement. `up/1` takes
`keep_one_owner_index:` ("Keeping one owner"). `down/1` takes
`drop_data:` (only `true` counts). A call with nothing to do (a database already at
the version) issues no statement but catalog reads.

**Locks and failure.** Every statement the library issues is
transactional DDL, run in the host migration's one transaction. When a
lock cannot be had within `lock_timeout` (a long query holding `users`,
say), Postgres fails the statement with `lock_not_available`, the
migration raises, and the whole transaction rolls back: nothing of that
migration is applied, the recorded version is unchanged, and running it
again later is safe. A call outside a transaction is refused before it
issues anything.

| version | what |
|---|---|
| 1 | `users.workshop_role` (its check, and a unique partial index `users_one_workshop_owner`: one owner at most; left out when the same call goes on to v2, which drops it), the Workshop's tables |
| 2 | any number of owners: drops `users_one_workshop_owner` where it exists. `down(version: 2)` makes it again only while at most one account is an owner, and otherwise raises with a sentence saying so and changes nothing |
| 3 | people to people: `workshop_messages.aside` (boolean, not null, default false, with a check: a person's text only), `workshop_tags` and `workshop_reactions` (docs/workshop.md, "The rows"). `down(version: 3)` drops the two tables and the column |
| 4 | thread names: `workshop_threads.named` (boolean, not null, default false: a person has named the thread; docs/workshop.md, "Thread names"). `down(version: 4)` drops the column |
| 5 | agents: `workshop_agents`, `workshop_threads.agent_id`, `workshop_messages.agent_id` and `handover_ref` (all nullable), a handover among an agent's kinds (v1's author check replaced by the same rule plus `handover`, a relaxation) and two checks of its own (docs/workshop.md, "The rows"). `down(version: 5)` drops the checks, the handovers, the columns and the table, and puts v1's author check back |
| 6 | reaction notes: `workshop_reads.reactions_seen_at` (timestamp, not null, its default the moment of the migration, so every reaction before it counts as seen; docs/workshop.md, "The bell"). `down(version: 6)` drops the column |
| 7 | my agent: `workshop_presence`, `workshop_agent_prefs`, `workshop_agent_requests`, `workshop_agent_events`, `workshop_agent_event_reads`; `workshop_messages.routed` (default false: no row rewritten), `routed_agent_id`, `move_agent_id`; a person's `move` among their kinds (the author check relaxed again) and a check keeping `move_agent_id` to a move, validated as it is added (a scan of `workshop_messages` under its lock). `down(version: 7)` drops them, the moves with them, and puts the author check back |
| 8 | personal pins: `workshop_pins` (`(user_id, thread_id)`, `pinned_at`; goes with the account and the thread). `down(version: 8)` drops it |
| 9 | an owner's Telegram: `workshop_telegram` (`user_id` the key, `REFERENCES users(id) ON DELETE CASCADE`; the sealed bot token, the bot's username, the paired chat, the pairing code's keyed digest and expiry, the two switches, a problem; docs/workshop.md, "Telegram"). `down(version: 9)` drops it, and refuses while it holds a row |
| 10 | facts, the knowledge base: `workshop_truths` (its `search` column generated, GIN-indexed), `workshop_truth_tags`, `workshop_truth_links`, `workshop_truth_cites`, `workshop_truth_disputes`, `workshop_truth_events`, `workshop_truth_event_reads`; `workshop_messages.truth_id` and `workshop_threads.truth_id` (nullable); the author check and v5's builder check relaxed (`truth` an agent's kind, `dispute` either's) and one new check (`truth_id` exactly on those two kinds), validated as it is added (a scan of `workshop_messages` under its lock). `down(version: 10)` deletes the `truth` and `dispute` lines, puts both checks back as v9 had them and drops the rest ("Facts (v10)"). From 0.10.0 nothing reads or writes these tables; a later release drops them |
| 11 | SHA-256 commits: `workshop_releases_sha` relaxed from 40 lowercase hex to 40 or 64 (a check replaced by a wider one, validated as it is added: one scan of `workshop_releases` under its lock), so a host whose git uses SHA-256 can record a release. Nothing else, and nothing outside `workshop_releases`. `down(version: 11)` puts the 40-hex check back; it counts and refuses over any release recorded with a 64-hex commit, and with `drop_data: true` deletes those releases first ("SHA-256 commits (v11)") |
| 12 | docs: `workshop_docs` (a row a version; its `search` column generated, GIN-indexed) and `workshop_doc_tags`, their checks and indexes (docs/workshop.md, "Docs", The rows). Two new, empty tables and nothing else: no column added to any table. `down(version: 12)` drops both; it counts and refuses over any tag and any doc version a person or an agent wrote (the library's seeded orientation is not counted), and with `drop_data: true` drops them anyway ("Docs (v12)") |

Each `down(version: N)` above first locks, then counts, what it would
take away: a table's rows, the rows whose value in a dropped column is
set (an `aside`, a `named` thread, an `agent_id`, a `routed` line, any
read mark's `reactions_seen_at`, any account's `workshop_role`, a release
with a 64-hex `sha`), and the handovers and moves it deletes. Any count above zero and it refuses,
changing nothing, unless `drop_data: true` (which skips the locks and
counts). A `version:` that is not an integer from 1 to the newest raises
an `ArgumentError` before anything, for `up/1` and `down/1` alike.

**`down/1`'s locks.** It locks the Workshop tables it will drop or alter
ACCESS EXCLUSIVE (it would take that lock anyway), then `users` SHARE
(the lightest lock that stops every write, so no role is granted between
the count and the drop, while reads go on), all until the commit. When
it goes on to v1's down, dropping `users.workshop_role` and its check
needs ACCESS EXCLUSIVE on `users`: an upgrade from the SHARE it holds,
which is exactly the weaker-then-stronger order "The order rule" (below)
keeps `up/1` from, and which can deadlock with an app transaction that
read `users` and then writes it. That happens only on an explicit
`down(version: 1)`, which a host should never have in a migration that
reaches a database people use; run it with the app stopped.

## Adopting tables you already have

A host that made the Workshop's tables with its own migrations, before
this library, holds them in v1's shape with no version recorded.
`up/1` refuses such tables (`Workshop.Migration.ShapeError`: "...
are here with no version recorded ...") until they are adopted:

```elixir
defmodule MyApp.Repo.Migrations.AdoptWorkshop do
  use Ecto.Migration

  def up do
    # Checks the tables are v1's shape and records version 1; nothing else.
    Workshop.Migration.adopt()
    # Then the later versions, as for any host.
    Workshop.Migration.up(version: 12)
  end

  # The tables held data before this migration: never drop them here.
  def down, do: :ok
end
```

The host keeps its own five (or however many) old migrations: on a
fresh database (dev, CI) they make v1's shape and this migration adopts
it the same way. `stamp(version: 1)` records the version without any
check; it is there for an expert who has verified the shape by other
means, and `adopt/1` is what a host wants.

**What `adopt/1` verifies.** It reads the catalog only, then:

- **The Workshop's v1 tables** (`workshop_threads`, `workshop_messages`,
  `workshop_files`, `workshop_reads`, `workshop_releases`): all there,
  each with exactly v1's columns (name; full type with its modifiers, as
  `format_type` renders it, so `timestamp(3)` is not `timestamp`;
  nullability; default; identity and generated columns are told apart:
  none missing, none extra, none different) and exactly v1's constraints
  (primary keys, foreign keys with their `ON DELETE`, checks: by name and
  definition, none extra, since an extra check or key could refuse the
  library's writes). Every v1 index by name and definition. An extra
  index of the host's on them is allowed when it is not unique (it can
  only make reads faster); an extra unique index is refused, and so is
  any invalid index (`indisvalid` false: an interrupted `CREATE INDEX
  CONCURRENTLY`).
- **`users`**: `workshop_role` is `text`, nullable, no default, with v1's
  check `users_workshop_role_known` exactly. v1's one-owner index
  `users_one_workshop_owner` may be there (then it must be v1's, and
  valid) or already dropped (v2 drops it anyway). Nothing else on `users`
  is looked at: its other columns, indexes and constraints are the host's.
- **No later table yet**: none of the tables v3, v5, v7, v8, v9 and v10 make
  (`workshop_tags`, ..., `workshop_pins`) exists, since their
  `create_if_not_exists` would take a foreign table as made.
- **Nothing outside ties itself to them.** Refused, by table: a foreign
  key from any other table (any schema) into a v1 table, since a delete
  of the library's could then reach the host's rows (`ON DELETE CASCADE`)
  or be refused by them; a trigger that is not Postgres's own
  (`tgisinternal`), since the library's writes would run the host's code;
  a rule; row level security enabled, or any policy, since either could
  hide rows from the library or refuse its writes.
- **Views are allowed.** A view or materialized view that reads the v1
  tables only reads, and Postgres refuses to drop a table or column a
  view depends on, so a later `down` fails instead of cascading. Each is
  named: in a `Logger.warning` when `adopt/1` succeeds, and in its error
  when it refuses.

Definitions are compared as Postgres renders them (`format_type`,
`pg_get_expr`, `pg_get_constraintdef`, `pg_get_indexdef`); NOT NULL is
read from the columns, not from Postgres 18's NOT NULL constraints.
**Deliberately not checked**: collations (a column's or the database's;
they change sort order, never what can be stored), column order,
storage, statistics and fill-factor settings, tablespaces, ownership and
grants, comments (but the version), and the sequences behind the `id`
columns beyond their defaults.

**Timestamp precision is checked.** The library's timestamps are
`timestamp` with microseconds (Ecto's `:utc_datetime_usec`); a host whose
own migrations used `:utc_datetime` or `:naive_datetime` made
`timestamp(0)` columns, and `adopt/1` refuses them ("expected ...
timestamp without time zone ..., found ... timestamp(0) without time
zone"). That is deliberate: the library writes and compares microseconds
(a card's spending, a read mark's `reactions_seen_at`, the order of a
thread's lines), and a column that rounds them to the second would make
those comparisons wrong without an error. Such a host widens the columns
in a migration of its own before adopting (`ALTER TABLE workshop_messages
ALTER COLUMN inserted_at TYPE timestamp`, and so on for each one; raising
a timestamp's precision does not rewrite the table), then adopts.

When everything matches, `adopt/1` sets the lock timeout and issues one
statement, `COMMENT ON TABLE public.workshop_threads IS '1'`, at once, so
an `up/1` after it in the same migration sees version 1. When anything
differs, it raises `Workshop.Migration.ShapeError` and changes nothing:

```
Workshop.Migration.adopt/1 refused: the tables here are not the Workshop's version 1, or something outside them is tied to them, so nothing was changed.
  workshop_threads:
    column title: expected title text not null, found title character varying(200) not null
    foreign key host_orders_thread_id_fkey on public.host_orders references it (FOREIGN KEY (thread_id) REFERENCES workshop_threads(id) ON DELETE CASCADE): a delete here could reach that table's rows
  workshop_messages:
    missing column withdrawn_at timestamp without time zone null
    trigger host_on_message: not the library's; its writes would run it
Views that read these tables (allowed; they only read): public.host_thread_titles
Bring them to v1's shape, and remove what ties other tables to them, with a migration of the host's own, then adopt again (docs/host.md, "Adopting tables you already have").
```

A database already at a version is left alone (`adopt/1` returns `:ok`);
one with no `workshop_threads` at all is refused ("there is no
workshop_threads table to adopt"): such a host runs `up/1`.

**The order rule.** Within one call, every statement that needs ACCESS
EXCLUSIVE on `users` runs before any statement that takes a weaker lock
on it. A transaction that holds a weaker lock on `users` (the foreign
keys' SHARE ROW EXCLUSIVE, say) and then asks for ACCESS EXCLUSIVE must
wait for every other session's lock on `users`, while those sessions may
be waiting for its own: an app transaction that has read `users` (ACCESS
SHARE) and then writes it (ROW EXCLUSIVE, which conflicts with SHARE ROW
EXCLUSIVE) waits for the migration, and the migration's ACCESS EXCLUSIVE
waits for that transaction's ACCESS SHARE. Postgres detects the cycle
and aborts one of them: a failed deploy, or a person's failed request.
Taking the strongest lock first leaves no such cycle: the migration only
ever waits, and with `lock_timeout` it gives up whole and can be retried.

**The exact contact with the host's `users` table**, adopting a v1-shaped
database and then `up(version: 12)` in one migration, in the order the
statements run:

| # | statement | lock on `users` | why |
|---|---|---|---|
| 1 | `adopt/1`: catalog reads (`pg_class`, `pg_attribute`, `pg_constraint`, `pg_index`, `pg_trigger`, `pg_policy`, `pg_rewrite`, `pg_depend`) | none | the check above |
| 2 | `SET LOCAL lock_timeout = '5s'`, then the stamp `COMMENT ON TABLE public.workshop_threads IS '1'` | none | adopt |
| 3 | v2, first: `DROP INDEX IF EXISTS "users_one_workshop_owner"` | ACCESS EXCLUSIVE, no scan (none when the index is already gone): from here to the commit nothing else reads or writes `users` | any number of owners |
| 4 | v3: `ALTER TABLE workshop_messages ADD COLUMN aside ...` and its check, validated by one pass over `workshop_messages` | (held) | asides |
| 5 | v3: `CREATE TABLE IF NOT EXISTS "workshop_tags"` (and `"workshop_reactions"`), each with `REFERENCES "users"("id")` | SHARE ROW EXCLUSIVE, no scan of `users` (the new tables are empty); already covered by 3 | a tag's and a reaction's account |
| 6 | v4: `ALTER TABLE workshop_threads ADD COLUMN named ...` | (held) | thread names |
| 7 | v5: `CREATE TABLE IF NOT EXISTS "workshop_agents"` (`REFERENCES "users"("id")`), its checks and indexes; `ALTER TABLE` adding `agent_id`, `status_agent_id`, `handover_ref`; the author check replaced and two new checks, validated by passes over `workshop_messages` | (held) | agents |
| 8 | v6: `ALTER TABLE workshop_reads ADD COLUMN reactions_seen_at ...` | (held) | reaction notes |
| 9 | v7: `CREATE TABLE IF NOT EXISTS` for `workshop_presence`, `workshop_agent_prefs`, `workshop_agent_requests`, `workshop_agent_events`, `workshop_agent_event_reads` (four of them `REFERENCES "users"("id")`), their checks and indexes; `ALTER TABLE workshop_messages` adding `routed`, `routed_agent_id`, `move_agent_id`; the author check replaced and one new check, validated by passes over `workshop_messages` | (held) | my agent |
| 10 | v8: `CREATE TABLE IF NOT EXISTS "workshop_pins"` (`REFERENCES "users"("id")`) | (held) | pins |
| 11 | v9: `CREATE TABLE IF NOT EXISTS "workshop_telegram"` (`REFERENCES "users"("id") ON DELETE CASCADE`; a new, empty table: no scan of `users`) | (held) | an owner's Telegram |
| 12 | v10: `CREATE TABLE IF NOT EXISTS` for `workshop_truths` (six references to `"users"("id")` in that one statement: `author_person`, `asked_by`, `confirmed_by`, `reviewed_by`, `pinned_by`, `ended_by`), `workshop_truth_tags`, `workshop_truth_links` (`by_person`), `workshop_truth_disputes` (`opened_by`, `opened_person`, `resolved_by`), `workshop_truth_events` (`actor_id`, `actor_person`), `workshop_truth_event_reads` (`user_id`), `workshop_truth_cites`, their checks and indexes; `ALTER TABLE` adding `workshop_messages.truth_id` and `workshop_threads.truth_id`; the author and builder checks replaced and one new check, validated by passes over `workshop_messages` | (held) | facts |
| 13 | v11: the release sha check replaced, validated by a pass over `workshop_releases` | (held) | SHA-256 commits |
| 14 | v12: `CREATE TABLE IF NOT EXISTS "workshop_docs"` (`actor_user`, `actor_person`: `REFERENCES "users"("id")`) and `"workshop_doc_tags"` (`created_by`), their checks and indexes | (held) | docs |
| 15 | the stamp `COMMENT ON TABLE public.workshop_threads IS '12'`, then the commit | all released at the commit | the version |

So in one migration, **reads and writes of `users` wait from statement
3 to the commit**: through the catalog changes on new, empty tables and
on the Workshop's own (`ALTER TABLE` adding nullable columns or columns
with constant defaults: no rewrite), and the passes over
`workshop_messages` that validate v3's, v5's, v7's and v10's checks, whose
length grows with the Workshop's messages, never with `users`.
`lock_timeout` bounds how long the migration waits for a lock, never how
long it holds it.

From an empty database `up(version: 12)` runs the same way: first, v1's
one statement on `users` itself, `ALTER TABLE users ADD COLUMN
workshop_role text, ADD CONSTRAINT users_workshop_role_known CHECK
(...)` (ACCESS EXCLUSIVE: no rewrite, one pass over `users` to check the
new, all-null column), and v2's drop (a no-op there); then v1's three
tables and the rest.

**A busy `users` table: two migrations, one kind of lock each.** For a
host that cannot have reads of `users` wait through steps 3 to 15, split
the upgrade so each transaction holds at most one kind of lock on
`users`:

```elixir
defmodule MyApp.Repo.Migrations.AdoptWorkshop do
  use Ecto.Migration

  # Only the index drop touches users: ACCESS EXCLUSIVE, no scan, held for
  # an instant (the stamp follows, then the commit).
  def up do
    Workshop.Migration.adopt()
    Workshop.Migration.up(version: 2)
  end

  def down, do: :ok
end

defmodule MyApp.Repo.Migrations.WorkshopToV10 do
  use Ecto.Migration

  # v3..v12: SHARE ROW EXCLUSIVE on users from the first foreign key to the
  # commit: writes to users wait, reads do not.
  def up, do: Workshop.Migration.up(version: 12)
  def down, do: :ok
end
```

The first blocks every query on `users` for the drop alone (no scan). The
second blocks writes to `users`, never reads, from its first foreign key
to its commit (the steps above from 5 on). Neither asks for a stronger
lock on `users` than one it holds. If either cannot have its lock within
`lock_timeout`, it fails whole, changes nothing and can simply be run
again. A host that wants no ACCESS EXCLUSIVE on `users` at all keeps the
one-owner index ("Keeping one owner", below). The migration test runs
exactly these two and holds what each touches.

## Keeping one owner

`up(version: 12, keep_one_owner_index: true)` passes over v2 without
dropping `users_one_workshop_owner`: the adoption with the least contact
with `users` (no ACCESS EXCLUSIVE at all; only the later tables' foreign
keys, SHARE ROW EXCLUSIVE). From an empty database it makes the index
(SHARE, after the foreign keys). The database is then at the version
asked with the index still there, and the index's presence is the
record: v2 is behind the database, so no later `up/1`, kept or not,
drops it, and re-running the same migration does nothing.

While the index is there the Workshop allows one owner at most. A
second owner's grant (`mix workshop.grant`, `Workshop.Release.grant/2`,
`Workshop.Roles.grant/4`) is refused before anything is written, dry run
or not, with `{:error, :one_owner_index}` and the sentence "This Workshop
allows one owner at most (it keeps the users_one_workshop_owner index):
make the owner a member first, or allow several owners with a migration
calling Workshop.Migration.allow_several_owners()"; two grants racing
past that check get the same answer from the index, never a raw unique
violation.

To allow several owners later, a migration of its own:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopSeveralOwners do
  use Ecto.Migration
  # The drop alone: ACCESS EXCLUSIVE on users for an instant, no scan.
  def up, do: Workshop.Migration.allow_several_owners()
  def down, do: :ok
end
```

It is idempotent (with the index gone it issues nothing), and at version
1 it is exactly v2 (the drop and the stamp). Prefer this to
`stamp(version: 2)` by hand: a stamp records a version without its
statements, and a stamp re-run in the wrong place moves the version
under the library.

## What the migrations touch outside workshop_*

Everything assumes the `public` schema and a `users` table there. The
version and `adopt/1`'s checks name `public.` explicitly; the migrations'
own statements (`ALTER TABLE users`, `CREATE TABLE ... REFERENCES
"users"`, the `DO` blocks' `ALTER TABLE workshop_...`) are unqualified
and so follow the connection's `search_path`, and every catalog lookup
before them uses `to_regclass('<table>')`, which resolves through the
same `search_path`: what is checked is what is altered, and another
schema's same-named objects are never mistaken for the Workshop's. Run
the migrations with `public` first on the `search_path` (Postgres's
default).

Only that `users` table, and only:

- **Its role column and check** (v1, first in its call): the catalog is
  read first, and a statement is issued only for what is missing. When
  both are missing, `ALTER TABLE users ADD COLUMN workshop_role text, ADD
  CONSTRAINT users_workshop_role_known CHECK (...)`: one statement,
  ACCESS EXCLUSIVE, which adds a nullable column with no default (no
  rewrite) and checks the new, all-null column (one pass over `users`).
  When the column is there and the check is not, `ALTER TABLE users ADD
  CONSTRAINT ...` alone (the same lock and pass). When both are there,
  nothing.
- **The one-owner index**: v1 makes it only when it is to stay (a call
  that stops at v1, or `keep_one_owner_index: true`), last in its call
  (`CREATE UNIQUE INDEX`: SHARE, writes wait, one pass); v2 drops it with
  `DROP INDEX IF EXISTS`, first in its call (ACCESS EXCLUSIVE, no pass),
  as does `allow_several_owners/1`.
- **Foreign keys to `users(id)`** from the Workshop's own new tables (v1:
  three tables; v3, v5, v7, v8, v9: nine more; v10: five more tables, thirteen
  foreign keys): SHARE ROW EXCLUSIVE, no scan
  of `users`.
- **Reads**: the catalog; `down/1`'s count (`SELECT count(*) FROM users
  WHERE workshop_role IS NOT NULL`, after `LOCK TABLE users IN SHARE
  MODE`); v2's down counts owners.
- **`down/1` with data dropped**: `down(version: 1, drop_data: true)`
  alone drops anything of `users`: `DROP INDEX IF EXISTS
  "users_one_workshop_owner"`, `ALTER TABLE users DROP CONSTRAINT IF
  EXISTS users_workshop_role_known`, `ALTER TABLE "users" DROP COLUMN IF
  EXISTS "workshop_role"` (ACCESS EXCLUSIVE).

Every lock is held until the host migration commits.

Never: an INSERT, UPDATE, DELETE, TRUNCATE, MERGE or COPY into any table
but the Workshop's own (v5's and v7's downs delete handovers and moves
from `workshop_messages`, and only with `drop_data: true` when there are
any), nor any statement naming another host table, nor any `EXECUTE` of
text built at run time. The operator tasks (`mix workshop.grant`,
`revoke`), not the migrations, write `users.workshop_role`.

## Upgrading

A host on version N adopts a later library with a migration of its own;
each keeps `def down, do: :ok` (see "Reversing an empty install" above
for the one exception). An app that ran v1 adopts v2:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopSeveralOwners do
  use Ecto.Migration
  # Drops a uniqueness rule: a relaxation, so code still running v1's
  # library (during a rolling deploy) works on the new schema.
  def up, do: Workshop.Migration.up(version: 2)
  def down, do: :ok
end
```

An app that made `users.workshop_role` and its one-owner index itself
(same name) gets it dropped the same way: v2 drops the index by name.

An app on v2 adopts v3 the same way:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopPeopleChat do
  use Ecto.Migration
  # A column with a constant default (no row rewritten) and two new
  # tables: expand-only.
  def up, do: Workshop.Migration.up(version: 3)
  def down, do: :ok
end
```

v3 is expand-only, but code still running v2's library during a rolling
deploy knows nothing of asides: a machine on the old code would hand the
agent an aside written through a machine on the new one. The window is the
deploy's; an app that runs more than one machine and cares should let the
deploy finish before people write asides (a single machine has no such
window).

An app on v3 adopts v4 the same way (`up(version: 4)`, `def down, do:
:ok`): one column with a constant default, expand-only. During a rolling
deploy a person's rename through a machine on v3's library leaves the flag
unset, so the agent could still rename that thread once; nothing else
differs.

An app on v4 adopts v5 the same way:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopAgents do
  use Ecto.Migration
  # A new table, three nullable columns and a check relaxed: expand-only.
  def up, do: Workshop.Migration.up(version: 5)
  def down, do: :ok
end
```

v5 adds its two new checks validated at once: one scan of
`workshop_messages` under its lock as the migration runs, its length
growing with the Workshop's messages (and, in a run that reaches v5, with
writes to `users` waiting meanwhile: "The exact contact with the host's
`users` table" above).

Nothing changes until an operator mints a builder: every thread and every
agent message before v5 is the deployer's, and with no builder the agent
API, the page and `bin/workshop` behave exactly as before (the wire gains
fields: a thread's `agent`, null; a status's `agent`, null; an agent author's `agent_id`, null; a
message's `handover_ref`, null; an inbox line's `ref` and `agent`). Mint
no builder until the deploy that brings v5 is done everywhere: a machine
still on the old code reads a builder's threads as the deployer's.

## What the host's own pages ask

```elixir
Workshop.enter?(reader)   # the page route, and whether to draw a Workshop row
Workshop.role(reader)     # "owner" | "member" | nil, for the shell's first frame
Workshop.me(reader)       # %{role: "owner", unread: 2} | nil, for the host's /me (unchanged by v2)
Workshop.Bell.notes(reader, before_ms, limit)
                          # [%{kind: "workshop", subject, note, line, sub, path, latest_ms, unread, card}]
Workshop.Bell.unread(reader)
Workshop.Bell.mark(reader, subject, at_ms)   # the bell's own "read up to here"
```

For anybody without a role each is false, nil, `[]` or 0. The host should
put no `workshop` key at all in `/me` for them (`me/1` is nil).

The library's own bell (`Workshop.Bell` in the client half) needs nothing
more of the host's server: its doors (`GET <path>/bell`, `POST
<path>/bell/read`) are among `workshop_routes/1`'s, behind the same door,
and it listens on the same socket and lobby as the page.

**What the client half needs from the host:**

- a router that treats a changed query as a navigation: from 0.8.0 one
  release picked is `<page_path>/releases?v=<version>`, the same path with
  a query; hand every new URL to the Workshop page (`Workshop.Route.fromUrl`,
  then `Workshop.Page.open`), comparing the whole route, never only the
  path (symptom otherwise: a release row changes the address but opens
  nothing on a narrow screen; docs/client.md, "Routes");
- the app shell at the page addresses (the list, a thread, the releases,
  "My agent"; the docs, from 0.10.0: `<page_path>/docs`,
  `<page_path>/docs/<slug>`, `<page_path>/docs/<slug>/v/<n>`,
  `<page_path>/docs/<slug>/history` and `<page_path>/docs/<slug>/edit`,
  which also serve `/docs/tags` and `/docs/new`; the knowledge base's old
  `<page_path>/knowledge` and `<page_path>/knowledge/<id>`, which the page
  sends on to the docs; the skills and one skill: `<page_path>/skills`
  and `<page_path>/skills/<name>`, from 0.7.0), for a role-holder only;
- the reader's role in the shell's first frame (`Workshop.role/1`) and in
  the host's `/me` (`Workshop.me/1`: `{role, unread}`);
- optionally, for a member's "Waiting for ..." under a card, the owner's
  name (`Config.ownerName`): give it only while there is exactly one owner
  (one row of `users WHERE workshop_role = 'owner'`); with several, or
  none, give `Nothing` and the page says "Waiting for an owner";
- a CSRF token the client sends as `x-csrf-token` on the people's POSTs,
  and a way to get a fresh one after a 403 `csrf` (the reference host
  answers it in its `/papi/me` as `csrf`). That endpoint is the host's,
  not the library's;
- the socket above.

## Operator tasks

```
mix workshop.grant <username> --role owner|member [--write]   # a dry run without --write
mix workshop.revoke <username> [--write]
```

Any number of accounts may be owners; an app that wants a single owner
grants one. Revoking the last owner, or making them a member, goes
through, and the line says so: `... No owner remains: no card can be
answered until one is granted` (the dry run: `no owner would remain, and
no card could be answered until one is granted`). The result map carries
`no_owner_left: true` then.

From a release, inside the running node (so open channels are told at
once on every machine):

```
bin/my_app rpc 'Workshop.Release.grant("alice", role: "owner")'
bin/my_app rpc 'Workshop.Release.grant("alice", role: "owner", dry_run: false)'
bin/my_app rpc 'Workshop.Release.revoke("bob", dry_run: false)'
```

`eval` writes the role too, but tells no open channel: they re-check
within a minute.

## Agents

The deployer is `WORKSHOP_AGENT_TOKEN`, configured as above. A builder
agent (docs/workshop.md, "Agents") is minted for one person who holds a
role, by an operator, with a dry run first; the write prints its token
this once (only its sha256 is stored) for the builder's own machine's
`workshop.env`. Minting and revoking are production writes: an owner's
card first.

```
mix workshop.agent mint <username> [--write]   # a dry run without --write
mix workshop.agent revoke <username> [--write]
mix workshop.agent list
```

From a release:

```
bin/my_app rpc 'Workshop.Release.mint_agent("bo")'
bin/my_app rpc 'Workshop.Release.mint_agent("bo", dry_run: false)'
# minted builder agent 3 "bo's agent" for bo. Its token, shown this once (...): wsa_...
bin/my_app rpc 'Workshop.Release.revoke_agent("bo", dry_run: false)'
# revoked agent 3 "bo's agent" of bo; its token no longer opens anything, and its 4 threads are the deployer's
bin/my_app rpc 'Workshop.Release.agents()'
```

`eval` does the same (each request asks the row again, so a revoke holds
at once on every machine either way). A refusal is a sentence: no such
account, no role ("grant one first"), already has an agent ("revoke it
first"). A builder has no name to choose: it is shown as "<username>'s
agent", from the username as it is at each read. **Taking a person's
role only suspends their builder**: granting the role again revives the
same token and its threads. **To end a builder, revoke it**; a revoked
builder never comes back. The host wires nothing else for builders: same
routes, same page, same socket.

## My agent (v7)

v7's two new checks (the author rule relaxed, and `move_agent_id` kept to
a move) are validated as they are added: a full scan of
`workshop_messages` under its lock, while writes to `users` wait (the
foreign keys before it hold SHARE ROW EXCLUSIVE on it to the commit); its
length grows with the Workshop's messages. A host with a very large messages table can add them `NOT
VALID` and `VALIDATE CONSTRAINT` after, in its own migration. A thread
moved to a builder may show that builder, from a low cursor, the thread's
lines from before v7 (they were not routed when written, so they follow
the thread's owner now): nothing it could not already read.

Adopt v7 with a migration calling `up(version: 7)`, serve the shell at
`<page_path>/agent` too (above), and, if the host wraps `bin/workshop`
under its own names, tell the page (`Config.agentSetup`: the env file,
the token's name, the command) so the panel's setup lines are right. The
online window is `config :workshop, online_window_s: 60` (seconds; never
from a request). Owners can now add their own builders and members ask
for theirs from the page (docs/workshop.md, "My agent"): every one rings
every owner's bell. The operator tasks above are unchanged.

## Pins (v8)

Adopt v8 with a migration calling `up(version: 8)`: one new table,
expand-only. A host's own list readers (none needed) see each person's
order change only for that person; the agent API is unchanged. A page on
an older library during a rolling deploy simply shows no pins.

## Telegram (v9)

Each owner may have the Workshop's bell sent to their own Telegram bot
too (docs/workshop.md, "Telegram"). Adopt v9 with a migration calling
`up(version: 9)` and `def down, do: :ok`: one new, empty table
(`workshop_telegram`, its key `REFERENCES users(id) ON DELETE CASCADE`),
expand-only; its one contact with `users` is that foreign key (row 11 of
the table above). Then two settings turn it on; without both, nothing is
offered and nothing is sent:

```elixir
# config/runtime.exs (or config.exs): where the links in a message point,
# never the request's Host header.
config :workshop, public_origin: "https://app.example.com"

# The secret the bot tokens are sealed under: at least 32 bytes, read when
# needed. The library derives its own key from it (PBKDF2, a salt of its
# own), so the host may hand it a secret it derives from its own.
config :workshop, encryption_secret: {MyApp.WorkshopHost, :telegram_secret, []}
```

```elixir
def telegram_secret do
  secret_key_base = MyAppWeb.Endpoint.config(:secret_key_base)
  Plug.Crypto.KeyGenerator.generate(secret_key_base, "myapp workshop telegram",
    length: 32,
    cache: Plug.Crypto.Keys
  )
end
```

Changing that secret makes every saved token unreadable: each owner's
panel then says "connect it again", and nothing is sent until they do.

**Below v9.** A host on 0.3.0 whose database is not yet at v9 keeps
working: taking or changing a role (`mix workshop.revoke`,
`Workshop.Release.revoke/2`, `Workshop.Roles`) checks for the table before
it deletes a Telegram row, so the off-switch never fails for want of it.
Telegram itself needs the table: leave `public_origin` and
`encryption_secret` unset until the migration has run (with them set and
no table, the Telegram doors and the queue fail, and the queue drops its
jobs with one warning each).

**What leaves the server.** Only `POST https://api.telegram.org/bot<token>/<method>`
for `getMe`, `getUpdates` and `sendMessage`, through OTP's `:httpc`
(`:inets` and `:ssl`, which the library starts), the certificate verified
against the operating system's trust store and the host name checked. A
release image needs CA certificates installed (`ca-certificates` on
Debian); without them every call fails closed and the panel says Telegram
did not answer. Calls are made from a background queue on each node
(`Workshop.Telegram.Outbox`): a request or a broadcast never waits on one.

**The log guard.** Telegram's API carries the token in the address's
path. The library never logs an address or a token, and its client turns
every failure into an atom; as a last guard it installs a primary
`:logger` filter (`Workshop.Telegram.Redact`) that, for events at
`:warning` and above that are a plain string or come from the HTTP stack
(`:httpc`, `:inets`, `:ssl`: by `mfa`, domain, or a crash or supervisor
report of their processes), replaces anything shaped like
`bot<digits>:<token>` with `bot[REDACTED]`. Other reports pass untouched
and unformatted, and nothing that goes wrong inside it (a raise, a throw,
an exit) escapes, so `:logger` never removes it.

**The token field and the host's logs.** The token arrives as the JSON
field `token` of `POST <path>/telegram/token`. Before the handler runs
the library blanks it in the conn's params, but Phoenix's own
"Parameters:" log line, and any error reporter that captures the conn,
are the host's: **add `"token"` to `config :phoenix, :filter_parameters`**
(Phoenix's own default is `["password"]`). With `Workshop.Web.Parsers`
the Workshop's bodies are not yet read when Phoenix logs, but a host
whose endpoint parses bodies another way relies on that filter alone.
Keep request bodies of that path out of an error service as you would a
password field.

**Tests.** A host's tests and dev server never call Telegram if they name
a stand-in: `config :workshop, telegram_http: MyApp.TelegramStub`, a
module implementing `Workshop.Telegram.Http` (`call(method, secret,
params, timeout_ms)`). Only `config/dev.exs` and `config/test.exs` should
name one.

## Facts (v10)

Adopt v10 with a migration of its own:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopTruths do
  use Ecto.Migration
  # New tables, two nullable columns, two checks relaxed and one new check
  # validated as it is added: expand-only.
  def up, do: Workshop.Migration.up(version: 10)
  def down, do: :ok
end
```

**From 0.10.0 the knowledge base is gone** ("Docs (v12)", below): v10
is still part of every upgrade, and its tables are made, but nothing
reads or writes them. Remove `config :workshop, truths: ...` from the
host's config: nothing reads the key any more.

**What v10 touches outside `workshop_*`**: five `CREATE TABLE` statements
naming `users` (`workshop_truths`, `workshop_truth_links`,
`workshop_truth_disputes`, `workshop_truth_events`,
`workshop_truth_event_reads`; thirteen foreign keys to `users(id)` among
them: `author_person`, `asked_by`, `confirmed_by`, `reviewed_by`,
`pinned_by`, `ended_by`, the pointer's `by_person`, `opened_by`,
`opened_person`, `resolved_by`, `actor_id`, `actor_person` and the event
reads' `user_id`; each `ON DELETE SET NULL` but the reads'
`CASCADE`): SHARE ROW EXCLUSIVE on `users`, no scan, held to
the commit, so writes to `users` wait for v10's length. No ACCESS
EXCLUSIVE on `users`, and no statement names another host table.

**Which scans run, under which lock.** v10 scans one table,
`workshop_messages`, three times, each under ACCESS EXCLUSIVE on
`workshop_messages` (held from the first to the commit): replacing the
author check, replacing the builder check, and adding the `truth_id`
check each validates every row. Splitting them into `NOT VALID` and
`VALIDATE` in the same migration would not shorten that hold (the
`ADD`'s ACCESS EXCLUSIVE is kept to the commit), so the library does not.
What waits: the Workshop's own reads and writes of messages (its pages
and the agent API), never the host's tables, and writes to `users` (the
foreign keys above). A pass over a few hundred thousand short rows takes
well under a second; at millions of messages, run it at a quiet moment.
A host whose `users` is busy keeps the two-migration pattern above
("A busy `users` table"): the first migration's ACCESS EXCLUSIVE on
`users` is instant, and the second holds only SHARE ROW EXCLUSIVE on it.

`down(version: 10)` counts and refuses over facts, their rows, and any
`truth` or `dispute` line, unless `drop_data: true`.

## Mock grids (v17)

Adopt v17 with a migration of its own (`Workshop.Migration.up(version:
17)`; `def down, do: :ok`). **What v17 touches outside `workshop_*`:
nothing.** One new table, `workshop_grids`, whose one foreign key names
`workshop_messages`. The viewer's new swipe event (`viewerswipev`) comes
with the library's JS. A grid's message may carry 24 images: the
multipart body stays within the 25 MB `Workshop.Web.Body` already allows.

Images (`GET <path>/files/:id`) are now answered `cache-control: private,
max-age=31536000, immutable`: a file never changes under its id, so a
reader's browser keeps it and a reload reads nothing. `private` forbids a
shared cache; a host with a CDN or proxy in front must pass that header
through unchanged and never cache the Workshop's paths itself (they need
the reader's session). Every JSON answer stays `private, no-store`.

## Questions in the chat (v16)

Adopt v16 with a migration of its own (`Workshop.Migration.up(version:
16)`; `def down, do: :ok`). **What v16 touches outside `workshop_*`:
nothing.** One new table, `workshop_forms`, whose foreign keys name
`workshop_threads` and `workshop_messages` only. The client's new ports
(`workshopStash`, `workshopUnstash`) come with the library's JS; a host
that installs the Workshop with `installWorkshop` needs nothing else.

## Docs in the chat (v15)

Adopt v15 with a migration of its own (`Workshop.Migration.up(version:
15)`; `def down, do: :ok`). **What v15 touches outside `workshop_*`:
nothing.** It adds a column with a constant default to `workshop_docs`
(`questions`, a catalog change) and its check (a read of that table under
its lock), and two tables, `workshop_doc_mentions` and
`workshop_doc_events`, whose foreign keys name `workshop_messages`,
`workshop_threads`, `workshop_releases` and `workshop_agents` only. No
statement names `users` or a host table. Nothing else changes for a
host: the new doors are among `workshop_routes/1`'s, and the client's new
channel event (`doc_event`) comes with the library's JS.

## Saved views (v14)

Adopt v14 with a migration of its own (`Workshop.Migration.up(version:
14)`; `def down, do: :ok`). **What v14 touches outside `workshop_*`**:
one `CREATE TABLE` naming `users`, `workshop_doc_views` (`updated_by`:
one foreign key to `users(id)`, `ON DELETE SET NULL`): SHARE ROW
EXCLUSIVE on `users`, no scan, to the commit; nothing in `users`
changes. It also adds a nullable column, `position`, to
`workshop_doc_tags` (the library's own table: a catalog change and a
check that reads its few hundred rows at most). Add the views' page
routes:

```elixir
get "/workshop/docs/views/new", PageController, :workshop
get "/workshop/docs/views/:slug/edit", PageController, :workshop
```

(A view's own address is `/workshop/docs?view=<slug>`: the docs' route,
with a query. A doc slugged `views`, made before 0.12.0, is hidden
behind the views' pages: rename it.)

## Queries and charts (v13)

Adopt v13 with a migration of its own:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopQueries do
  use Ecto.Migration
  # One new, empty table: expand-only.
  def up, do: Workshop.Migration.up(version: 13)
  def down, do: :ok
end
```

**What v13 touches outside `workshop_*`**: one `CREATE TABLE` naming
`users`, `workshop_queries` (`actor_user`, `actor_person`: two foreign
keys to `users(id)`, `ON DELETE SET NULL`): SHARE ROW EXCLUSIVE on
`users`, no scan, to the commit. Nothing in `users` changes, and no other
host table is named.

**The page routes.** Add the queries' addresses to the shell's routes
(`/docs/queries` is served by `/docs/:slug`):

```elixir
get "/workshop/docs/queries/:name", PageController, :workshop
get "/workshop/docs/queries/:name/edit", PageController, :workshop
get "/workshop/docs/queries/:name/history", PageController, :workshop
```

(A doc whose slug is `queries`, made before 0.11.0, is hidden behind the
queries' list: rename it. New docs never take that slug.)

### Charts: the static file

The library ships Apache ECharts 5.6.0 (Apache-2.0, its notice in
`priv/static/ECHARTS-NOTICE.txt`) as `priv/static/echarts.esm.min.js`,
1 MB, never in a host's bundle. Serve it from the library's own
`priv/static`, in the endpoint before the router:

```elixir
plug Plug.Static,
  at: "/workshop-assets",
  from: {:workshop, "priv/static"},
  only: ~w(echarts.esm.min.js)
```

and, if it is served anywhere else, name the URL to the client:
`installWorkshop(app, csrfToken, { Socket, echartsUrl: "/your/path/echarts.esm.min.js" })`.
A page fetches it only when a line, bar or combo chart is on screen. A
Content-Security-Policy must allow the script from the host's own origin
(`script-src 'self'` does).

### The settings

```elixir
config :workshop,
  query_timeout_ms: 5_000,   # a run's statement timeout: 100 to 5,000 (default 5,000)
  query_concurrency: 2,      # runs at once on a node: 1 to 4 (default 2)
  query_repo: nil            # the repo queries run on (default: the Workshop's repo)
```

Each run holds one connection of that repo's pool for at most the
timeout plus 2 s; with `query_concurrency` at 2, charts take at most two
connections of a node's pool.

### Connection poolers

Transaction pooling (pgbouncer in `pool_mode = transaction`, and poolers
like it) is supported from 0.12.2. The host's repo must already use
unnamed prepared statements (`prepare: :unnamed`), as Ecto requires
behind such a pooler. What the library guarantees:

- every statement of a run but the role check is inside one of two
  transactions (the prepare's, the run's), so each transaction reaches one
  server connection: the read-only setting and the timeouts (`SET
  TRANSACTION`, `SET LOCAL`), the PREPARE and its DEALLOCATE, the query,
  and `pg_advisory_unlock_all()`. Nothing is set on the session;
- a session advisory lock a saved query takes is released inside the
  run's transaction, whether the query answered, failed or ran past its
  timeout (it runs under a savepoint), so no pooled server connection is
  left holding one (Ecto's migration lock is an advisory lock);
- the role check (`Workshop.Queries.Guard`) is a statement of its own and
  may reach another server connection, but always as the same login role;
  what it reads is the role's (attributes, memberships, grants), not the
  connection's. A host that runs `SET ROLE` at session level behind a
  transaction pooler gets no such guarantee for its own queries either;
- a run that is killed (2 s past its timeout) drops its client
  connection mid-transaction. With no pooler the backend ends, and with it
  every lock and prepared statement. Behind a transaction pooler the
  pooler cannot hand on a server connection in an unknown transaction
  state: pgbouncer closes it, which ends that backend the same way. A
  prepared statement left by a kill between PREPARE and DEALLOCATE has a
  random 64-bit name and dies with its connection. This last case is
  reasoned, not tested: the suite has no pooler.

### Fencing queries

**Queries refuse to run** (no override) when the repo's role is:

- a **superuser**: server files (`pg_read_file`, `pg_ls_dir`), every
  role's password hash, ending any session, reloading the configuration,
  and replication slots that outlive the rollback and can fill the disk;
- **REPLICATION**: replication slots and the log stream;
- a member of `pg_read_server_files`, `pg_write_server_files` or
  `pg_execute_server_program` (the server's files and programs),
  `pg_signal_backend` (ending other roles' sessions), `pg_monitor`
  (every session's SQL, the server's settings), `pg_read_all_data` (every
  table of every database the role can connect to, not only this app's:
  reading the app's data is accepted, reading past it is not) or
  `pg_checkpoint`;
- able to use **dblink** (EXECUTE on a dblink function) or a **foreign
  server** (postgres_fdw): a second connection that is not read-only,
  commits its own writes, can outlive the rollback and can reach the
  database host's network.

The check covers every role the session can become: the role it is,
the session user (a host that connects as a superuser and runs `SET
ROLE` is still a superuser's session), and every role the session user
is a member of, inheriting or not, directly or not (a query can
`set_config('role', ...)` to any of them). It is one catalog query, once
a node per repo, and its answer is kept until the node restarts: a role
given more power later is not noticed until then. The Queries page,
each chart, the run door (409 `queries_off`) and `bin/workshop query run`
(exit 16) say which. A host on a managed database whose app role is
none of these needs nothing; one whose app role is a superuser (common in
development and on some hosts) needs the fence below for queries at all.

**What the default exposes** (queries on the app's own role, no fence):
every table the app reads, emails included (decided on purpose: every
role-holder and both agents may write queries); ending the app's own
database sessions (`pg_terminate_backend` on its own role); holding the
advisory locks the app uses and a table's ACCESS SHARE lock for 5 s,
which queues a migration's lock behind it; CPU and temporary disk for
5 s a run (at most 2 runs a node, and 20 s of running time a minute a
caller); and `pg_logical_emit_message`, which writes to the database's
log from a read-only transaction (about 1 GB in a 5 s run: with log
archiving or replicas that is disk and bandwidth). The app's memory is
not on that list: whatever the role, the saved SQL is first prepared on
its own (so it cannot close the wrapper around it) and the wrapper's
names are fresh each run, and the database sends a run's rows only while
their total is within about 1 MB. What the database itself spends
building a large row is bounded only by the statement timeout.

**The host's remaining jobs**, then:

- revoke `pg_logical_emit_message` from `PUBLIC` (the lines below);
- no dblink or postgres_fdw the app's role may use (queries refuse to
  run otherwise);
- accept that a role-holder's query can end the app's own database
  sessions, or fence queries with `query_repo` (below).

**The fence** is a **separate database role that can log in**, granted
`SELECT` on the tables queries may read and nothing else, and a repo
connected as it:

```sql
-- as a superuser
CREATE ROLE myapp_queries LOGIN PASSWORD '...'
  NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOINHERIT CONNECTION LIMIT 2;
ALTER ROLE myapp_queries SET statement_timeout = '5s';
ALTER ROLE myapp_queries SET temp_file_limit = '100MB';
ALTER ROLE myapp_queries SET work_mem = '16MB';
GRANT CONNECT ON DATABASE myapp TO myapp_queries;
GRANT USAGE ON SCHEMA public TO myapp_queries;
GRANT SELECT ON orders, plans, signups TO myapp_queries;
-- Postgres 17 and later (16 and earlier: the same without the last boolean)
REVOKE EXECUTE ON FUNCTION pg_logical_emit_message(boolean, text, text, boolean) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_logical_emit_message(boolean, text, bytea, boolean) FROM PUBLIC;
```

And check:

- it is a member of no other role: not the app's role (it would inherit
  every table) and no predefined role (`\du myapp_queries` shows none);
- no `dblink` or `postgres_fdw` it may use (or no such extension);
- the app's own `SECURITY DEFINER` functions that `PUBLIC` may execute
  run as their owner: a query can call them (`SELECT p.oid::regprocedure
  FROM pg_proc p WHERE p.prosecdef AND has_function_privilege('myapp_queries',
  p.oid, 'EXECUTE')` lists them; revoke from `PUBLIC` what a query must
  not call);
- the fence still lets a query read the catalog: table and column names,
  function sources, other roles' names. Do not keep secrets there;
- the fence does nothing for the app's memory: that is the library's
  bound (above), whichever role runs.

The SQL of a run goes to the database with `log: false`, so Ecto's logger
does not print it; a host's own telemetry handlers on the repo's
`[..., :query]` event still receive it (and its parameters, of which a
run has none), so a handler that ships queries elsewhere ships saved SQL
too.

```elixir
defmodule MyApp.QueriesRepo do
  use Ecto.Repo, otp_app: :my_app, adapter: Ecto.Adapters.Postgres
end
# started in the host's tree, pool_size 2, its own DATABASE_URL credentials
config :workshop, query_repo: MyApp.QueriesRepo
```

A `SET LOCAL ROLE` inside the app's own connection is **not** a fence:
any query can step back out of it (`SELECT set_config('role', 'none',
true), query_to_xml('select * from users', ...)` runs the second part as
the session's user), so the library offers no such switch. Parsing SQL
for table names is not a fence either. A login role of its own is.

## Docs (v12)

Adopt v12 with a migration of its own:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopDocs do
  use Ecto.Migration
  # Two new, empty tables: expand-only.
  def up, do: Workshop.Migration.up(version: 12)
  def down, do: :ok
end
```

**What v12 touches outside `workshop_*`**: two `CREATE TABLE` statements
naming `users`: `workshop_docs` (`actor_user` and `actor_person`) and
`workshop_doc_tags` (`created_by`), three foreign keys to `users(id)`,
each `ON DELETE SET NULL`. Each takes SHARE ROW EXCLUSIVE on `users`, no
scan (the new tables are empty), held to the commit: writes to `users`
wait for v12's length, a few catalog changes. No column, row or index of
`users` changes, no ACCESS EXCLUSIVE on it, no statement names another
host table, and v12 scans no table at all (its checks are on new, empty
tables).

**Then the page and the router.** The docs' doors are among
`workshop_routes/1`'s (nothing to add). Serve the app shell at the docs'
page addresses ("The router", above). The orientation doc is seeded with
the library's starter text the first time docs are read; edit it to say
what your app is and how you work. Nothing to configure, and nothing to
turn on: docs are on for every role-holder.

**What 0.10.0 removed**, and what a host changes:

- the knowledge base: its pages, its doors (`/truths...`, `brief`), its
  bell entries and Telegram lines, `bin/workshop`'s `brief`, `fact`,
  `facts`, `truth`, `truths` and `send --cite`, the agent's note, and the
  people's list's `truths` key. A host's `AGENTS.md` that says to run
  `bin/workshop brief` says `bin/workshop orientation` instead.
- `config :workshop, truths:`: remove it (it is not read).
- the page routes `<page_path>/knowledge` and `<page_path>/knowledge/:id`
  remain useful (old links land on the docs); add the docs' addresses.
- v10's tables stay, unread and unwritten, so a rollback to 0.9 finds
  them as it left them; a later release drops them (an expand-then-
  contract in two releases).

**Rolling deploys.** Old and new machines answer side by side for a
moment: a machine still on 0.9 serves the knowledge base (its tables are
there), a new one serves docs. Nothing a new machine writes is read by an
old one, and the reverse: no switch to sequence.

## SHA-256 commits (v11)

A host whose git repository uses SHA-256 object ids has 64-hex commits.
From 0.5.0 the Workshop takes them everywhere it names a commit: a deploy
card's ref `deploy-<64 hex>`, a merge card's `merge-<64 hex>` (the only
refs over 64 characters, at most 71; `Workshop.Rules.check_ref/1`), a
release's `sha` (`bin/workshop release --sha`, `POST releases`) and the
running build's commit (`WORKSHOP_BUILD_SHA`), so such a card reads
"Shipping" and then "Live in" exactly as a 40-hex one does. A host on
SHA-1 (40 hex) sees no change.

Adopt v11 with a migration of its own:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopSha256 do
  use Ecto.Migration
  # One check on workshop_releases replaced by a wider one: a relaxation,
  # validated as it is added (a scan of the releases, a moment).
  def up, do: Workshop.Migration.up(version: 11)
  def down, do: :ok
end
```

It holds ACCESS EXCLUSIVE on `workshop_releases` alone, for the scan, and
names no other table. Code still running 0.4.0 on the v11 schema is
unchanged: it never writes a 64-hex sha (its own check refuses one), and
it reads every release row as before. Record no 64-hex release until the
deploy carrying 0.5.0 is on every machine.

## Usernames

No account should be called agent, claude, system, admin, support or
moderator, nor anything that folds to one, nor the app's own name. That is
the host's username rule; `Workshop.Names.reserved/0` lists the
Workshop's names and `Workshop.Names.reserved?/1` is a minimal check
(compatibility-normalised, lowercase, separators dropped, with affixes
such as `the_agent`, `admin_team`). A host with a stronger lookalike
folding should use its own.

## Per node

The rate limits' counters (`Workshop.Limiter`) and the upload slots
(`Workshop.UploadSlots`) live on each node, started by the library's own
application. Everything else (rows, budgets, the agent's inbox wake-ups,
the channels' pushes, role changes) goes through Postgres or the PubSub,
so it holds across a cluster.

## Skills

The library ships skills (`skills/`, skills/README.md): procedures and
stack know-how an agent loads when a task calls for it (migrations,
queries, diagnosing bugs, a security review, accessibility, UI
components, Elm). A host carries them as managed copies in its own repo,
so its agents load them like any other skill. The app's own facts stay
the host's: a skill never states an app's commands, ports or branches.

**On adoption, and on every upgrade of the library**, from the app's
root (the library is read from where the dependency is, `deps/workshop`):

```
mix workshop.skills            # dry run: each file and what would happen to it
mix workshop.skills --write    # copy, update, remove; write the lock
```

then commit `.claude/skills/workshop-*` and the lock with the upgrade, so
its diff shows how the procedures changed. From 0.7.0 people can also
read the library's skills in the Workshop (docs/workshop.md, "Skills"):
the host serves its shell at `<page_path>/skills` and
`<page_path>/skills/<name>` ("The router"); that page shows the
library's text at the pinned version and changes nothing an agent loads. What `--write` does:

- Each library skill `skills/<name>/` becomes
  `.claude/skills/workshop-<name>/`. Every file is the library's, byte for
  byte, except that a Markdown file carries one managed line,
  `Workshop.Skills.notice/0` (in a `SKILL.md`, the first line after the
  frontmatter, so the frontmatter still parses), and a `SKILL.md`'s
  `name` becomes its folder's, `workshop-<name>`; a cross-reference the
  library writes `skill:<name>` becomes `workshop-<name>` too.
- `.claude/skills/.workshop-skills.lock` (JSON) records the library's
  version, its commit when the dependency is a git checkout (else
  `null`), and every managed file's sha256. A file is managed exactly when
  the lock names it.
- A skill (or a file) gone from the library is removed, and listed first.
- A managed file the host edited (its bytes are not the lock's) is never
  overwritten or removed: `--write` refuses, writes nothing, and lists
  them. `--force` overwrites them. A change to a skill belongs in the
  library, as a pull request there.
- Nothing else is touched: no folder not named `workshop-*`, no file the
  lock does not name (a host's own `workshop-*` folder included). A host
  file already where a library file goes, and different, counts as an
  edit.
- `--dir PATH` writes somewhere else (default `.claude/skills`).
- No symlink is followed: every path from the destination down (the
  directory, each `workshop-*` folder, each file, the lock) is checked
  first, and one symlink refuses the whole run, `--force` or not. Each file
  is written under a temporary name in its folder and renamed into place,
  the lock last: a run that dies part way is healed by the next `--write`.
- A run killed outright (power, `kill -9`) may leave a temporary file,
  `.<name>.workshop-tmp-<n>`, in a `workshop-*` folder it manages. Such
  names are only ever the tool's and are safe to delete by hand: the dry
  run lists them as `stray`, `--check` fails on them, and `--write` removes
  them. Only the folders the lock or the library names are looked in; a
  host's own `workshop-*` folder is never read or touched.
- A run that cannot go on says why in one line and exits 1: a symlink, a
  lock this tool did not write, a library file with CRLF line endings, a
  library with no `skills/`, or a file the disk refuses while writing (a
  folder not writable, a read-only file system, a temporary name already
  taken, which is then left as it is).

**Line endings.** The copies are checked byte for byte, so git must not
convert them. Add this line to the app's `.gitattributes` (`--write` says
so while it is missing; it never edits the file itself):

```
.claude/skills/workshop-*/** -text
```

Without it, a checkout with `core.autocrlf` turns every copy's line
endings and the test reports every file as edited. The library's own
`.gitattributes` keeps its `skills/` unconverted the same way.

**The lock is trusted only as far as the repo is.** It says which files
the tool manages; anyone who can commit to the host can change it, and so
what the tool overwrites or removes (always inside `workshop-*` folders
under the destination). Review a change to it like any other.

`mix workshop.skills --check` exits 1 with the list when any managed
file is missing, stale (an older copy of the library's: the library moved
and `--write` was not run), edited in the host, or left over from a skill
the library dropped, and exits 0 when all match. It compares the files and
the lock's hashes; the lock's version and commit are a record.

**The test**, one line in the host's suite, which fails with the same
list (`Workshop.Skills.check!/1` raises `Workshop.Skills.OutOfDate`):

```elixir
defmodule MyApp.WorkshopSkillsTest do
  use ExUnit.Case, async: true
  test "skills match the library", do: assert(Workshop.Skills.check!() == :ok)
end
```

It reads `.claude/skills` relative to the current directory (the app's
root under `mix test`); pass `check!(dir: "...")` for another. It is a
development-time check: a release ships no `skills/`, and there it raises
`Workshop.Skills.Error` saying so.

**The line for the host's `AGENTS.md`**, read at every session start:

> The Workshop library's skills are in `.claude/skills/workshop-*`: load
> one when its description fits the task. They are how-to, never
> permission. Where a skill and this file (or the app's knowledge base)
> disagree, this file wins. Never edit a managed copy.
