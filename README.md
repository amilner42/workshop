# workshop

A private chat inside a Phoenix app where the people building it talk with
their development agent.

- **Role-holders only.** One or more owners and a few members (an app that
  wants a single owner grants one). For everyone else
  (guests, other accounts, an admin's read-only view) the Workshop does not
  exist: every door answers as an unknown address.
- **An agent with a token.** A Claude Code session on an owner's laptop
  reads and writes through a bearer-token API, long-polling so it wakes
  only when someone writes (`bin/workshop`).
- **Builders, optionally.** A person may have their own builder agent:
  an owner adds their own from the page ("My agent"), a member asks for
  one there and an owner approves it, and an operator can still mint one
  (`mix workshop.agent`). It hears only the threads its person starts,
  works them up to a pull request on their own machine and hands over;
  the server refuses it every door that approves or ships
  (`docs/workshop.md`, "Agents", "My agent").
- **Ship cards.** The agent posts a card naming the exact commit it wants
  to ship; only an owner's tap approves it (any owner's, the first tap
  only), and the agent checks
  that approval by card id before it acts, then spends it.
- **Releases.** After each deploy the agent writes up what shipped, beside
  the commit the running build reports.
- **Truths.** Agents save short facts and decisions about the app as they
  learn them, in the thread where they learned them, cite them on the
  messages that lean on them, and read them at session start
  (`bin/workshop brief`). Anyone with a role can dispute one: it is
  withheld from every agent at once and a correction thread opens. Truths
  are notes, never approvals (`docs/workshop.md`, "Truths").
- **Knowledge, for people.** A truth born in a thread is a line with a
  small mark; an agent's message says which truths it used; a new thread
  shows what the agent reads first; a Knowledge tab beside Releases
  lists, searches and verifies them, and each truth has a page with its
  provenance, flags, history and pointers. "Wrong?" on any of them opens
  the correction (`docs/client.md`, "Knowledge").
- Threads, images (sniffed by their bytes, never trusted by name), quick
  replies, the agent's live status, unread counts, archiving, a bell.
- **Skills.** Checked procedures and stack know-how (migrations, queries,
  diagnosing bugs, security review, accessibility, UI components, Elm)
  that an agent loads when a task calls for them, copied into the app with
  `mix workshop.skills --write` and held in step by a one-line test
  (`skills/README.md`; docs/host.md, "Skills").

Server: Elixir (Phoenix, Ecto, Postgres). Client: Elm, JS and CSS
(`docs/client.md`). The model and the API: `docs/workshop.md`. The host
contract: `docs/host.md`. Running the agent: `docs/agent.md`.

## Install (about ten minutes)

The host app needs Phoenix 1.7+, Postgres, and a `users` table with a uuid
`id` and a unique `name` (the username); see `docs/host.md`.

**1. The dependency.**

```elixir
{:workshop, github: "OWNER/workshop", ref: "<a commit>"}
```

**2. Config** (`config/config.exs`):

```elixir
config :workshop,
  repo: MyApp.Repo,
  pubsub: MyApp.PubSub,
  host: MyApp.WorkshopHost
```

and only in `config/dev.exs`, so a local agent can talk to a dev server:

```elixir
config :workshop, dev_agent_token: "dev-only-fake-workshop-token-local-servers-only"
```

**3. Who is reading** (`lib/my_app/workshop_host.ex`): nil for a guest and
for any session that must not see the Workshop.

```elixir
defmodule MyApp.WorkshopHost do
  @behaviour Workshop.Host
  @impl true
  def reader(conn), do: conn.assigns[:current_user] && conn.assigns.current_user.id
  @impl true
  def socket_reader(socket), do: MyApp.Accounts.user_id_for_socket(socket)
end
```

**4. The migration** (after the one that makes `users`):

```elixir
defmodule MyApp.Repo.Migrations.AddWorkshop do
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 11)
  # Never reverse the Workshop over what people wrote in it.
  def down, do: :ok
end
```

An app on an earlier version adopts a later one with a new migration of
its own calling `up(version: N)`. An app that made the Workshop's tables
itself before this library runs `Workshop.Migration.adopt()` first: it
checks they are v1's shape and records the version, touching nothing
else. `down/1` refuses to drop anything that holds data unless passed
`drop_data: true`. All of it, and exactly what the migrations do to the
host's `users` table: docs/host.md, "The migration", "Adopting tables you
already have".

**5. The router**, at the top level:

```elixir
import Workshop.Router

workshop_routes(
  before: [:fetch_session, MyAppWeb.Plugs.CurrentUser],
  forgery: [:protect_from_forgery]
)
```

and the page, a role-holder's only:

```elixir
get "/workshop", PageController, :workshop
get "/workshop/t/:id", PageController, :workshop
get "/workshop/releases", PageController, :workshop
get "/workshop/agent", PageController, :workshop
get "/workshop/knowledge", PageController, :workshop
get "/workshop/knowledge/:id", PageController, :workshop

def workshop(conn, _params) do
  if Workshop.enter?(MyApp.WorkshopHost.reader(conn)),
    do: render(conn, :app_shell),
    else: raise(Phoenix.Router.NoRouteError, conn: conn, router: MyAppWeb.Router)
end
```

**6. The endpoint**: the Workshop reads its own bodies after its door.
Replace `plug Plug.Parsers, ...` with `plug Workshop.Web.Parsers, ...`
(same options).

**7. The socket**: `channel "workshop:*", Workshop.Channel`.

**8. The token**: set `WORKSHOP_AGENT_TOKEN` (32 bytes or more:
`openssl rand -base64 48`) in production's secrets. Unset, the agent API
is closed.

**9. Grant**: a dry run, then the write. Any number of accounts may be
owners; each owner's sign-in can approve a deploy, so grant as few as you
need (one, if the app wants a single owner).

```
mix workshop.grant alice --role owner
mix workshop.grant alice --role owner --write
```

In production, `bin/my_app rpc 'Workshop.Release.grant("alice", role: "owner", dry_run: false)'`.

**10. The agent's laptop**: copy `bin/workshop` into the app (or call it
from here), write `~/.config/workshop/workshop.env` (mode 600) with
`WORKSHOP_URL=https://app.example.com` and `WORKSHOP_TOKEN=...`, and give
the agent `docs/agent.md`.

**11. Skills**: `mix workshop.skills` (a dry run), then `mix
workshop.skills --write`; commit `.claude/skills/workshop-*` and the lock,
add the one-line test and the `AGENTS.md` line from docs/host.md,
"Skills". Run `--write` again on every upgrade.

## Developing

`bin/check` runs everything: the format check, a compile with warnings as
errors, and the tests (they need Postgres on localhost, user and password
`postgres`; they make and drop `workshop_test*` databases).

## License

MIT. A skill that adapts or quotes a third-party work carries that work's
notice in its own `LICENSE-upstream.txt` (skills/README.md, "Licensing").
