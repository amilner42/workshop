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
  build_sha_env: "WORKSHOP_BUILD_SHA"  # the env var naming the running build's commit
```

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

The host's own page routes, for the client's four addresses, serve the
app shell only to a role-holder:

```elixir
scope "/", MyAppWeb do
  pipe_through :browser
  get "/workshop", PageController, :workshop
  get "/workshop/t/:id", PageController, :workshop
  get "/workshop/releases", PageController, :workshop
  get "/workshop/agent", PageController, :workshop
end

def workshop(conn, _params) do
  if Workshop.enter?(MyApp.WorkshopHost.reader(conn)),
    do: render(conn, :app_shell),
    else: raise(Phoenix.Router.NoRouteError, conn: conn, router: MyAppWeb.Router)
end
```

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
  def up, do: Workshop.Migration.up(version: 8)
  def down, do: Workshop.Migration.down(version: 1)
end
```

It must run after the migration that makes `users`. v1 makes each piece
only where it is missing, so an app that already holds exactly this shape
runs it as a no-op that records the version (on `workshop_threads`'
comment). A later version of the library is adopted with a new host
migration calling `up(version: N)`.

| version | what |
|---|---|
| 1 | `users.workshop_role` (its check, and a unique partial index `users_one_workshop_owner`: one owner at most), the Workshop's tables |
| 2 | any number of owners: drops `users_one_workshop_owner` where it exists. `down(version: 2)` makes it again only while at most one account is an owner, and otherwise raises with a sentence saying so and changes nothing |
| 3 | people to people: `workshop_messages.aside` (boolean, not null, default false, with a check: a person's text only), `workshop_tags` and `workshop_reactions` (docs/workshop.md, "The rows"). `down(version: 3)` drops the two tables and the column |
| 4 | thread names: `workshop_threads.named` (boolean, not null, default false: a person has named the thread; docs/workshop.md, "Thread names"). `down(version: 4)` drops the column |
| 5 | agents: `workshop_agents`, `workshop_threads.agent_id`, `workshop_messages.agent_id` and `handover_ref` (all nullable), a handover among an agent's kinds (v1's author check replaced by the same rule plus `handover`, a relaxation) and two checks of its own (docs/workshop.md, "The rows"). `down(version: 5)` drops the checks, the handovers, the columns and the table, and puts v1's author check back |
| 6 | reaction notes: `workshop_reads.reactions_seen_at` (timestamp, not null, its default the moment of the migration, so every reaction before it counts as seen; docs/workshop.md, "The bell"). `down(version: 6)` drops the column |
| 8 | personal pins: `workshop_pins` (`(user_id, thread_id)`, `pinned_at`; goes with the account and the thread). `down(version: 8)` drops it |
| 7 | my agent: `workshop_presence`, `workshop_agent_prefs`, `workshop_agent_requests`, `workshop_agent_events`, `workshop_agent_event_reads`; `workshop_messages.routed` (default false: no row rewritten), `routed_agent_id`, `move_agent_id`; a person's `move` among their kinds (the author check relaxed again) and a check keeping `move_agent_id` to a move, validated as it is added (a scan of `workshop_messages` under its lock). `down(version: 7)` drops them, the moves with them, and puts the author check back |

An app that ran v1 adopts v2 with its own migration:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopSeveralOwners do
  use Ecto.Migration
  # Drops a uniqueness rule: a relaxation, so code still running v1's
  # library (during a rolling deploy) works on the new schema.
  def up, do: Workshop.Migration.up(version: 2)
  def down, do: Workshop.Migration.down(version: 2)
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
  def down, do: Workshop.Migration.down(version: 3)
end
```

v3 is expand-only, but code still running v2's library during a rolling
deploy knows nothing of asides: a machine on the old code would hand the
agent an aside written through a machine on the new one. The window is the
deploy's; an app that runs more than one machine and cares should let the
deploy finish before people write asides (a single machine has no such
window).

An app on v3 adopts v4 the same way (`up(version: 4)`, `down(version:
4)`): one column with a constant default, expand-only. During a rolling
deploy a person's rename through a machine on v3's library leaves the flag
unset, so the agent could still rename that thread once; nothing else
differs.

An app on v4 adopts v5 the same way:

```elixir
defmodule MyApp.Repo.Migrations.WorkshopAgents do
  use Ecto.Migration
  # A new table, three nullable columns and a check relaxed: expand-only.
  def up, do: Workshop.Migration.up(version: 5)
  def down, do: Workshop.Migration.down(version: 5)
end
```

v5 adds its two new checks validated at once: one scan of
`workshop_messages` under its lock as the migration runs, a moment at a
Workshop's size.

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

- the app shell at the four page addresses (the list, a thread, the
  releases, "My agent"), for a role-holder only;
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
`workshop_messages` under its lock. That is a moment at a Workshop's
usual size; a host with a very large messages table can add them `NOT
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
