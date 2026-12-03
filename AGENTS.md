# Agent instructions

Rules for an agent working in this repository. Short on purpose; the
detail is in `docs/`.

## What this is

`workshop`: a private chat inside a Phoenix app where role-holders (one
or more owners, some members) talk with a development agent that reads
and writes through a token API, posts ship cards only an owner can
approve, and records releases. Elixir on the server (`lib/`), Elm, JS and CSS on the
client (`elm/`, `assets/`), `bin/workshop` for the agent's laptop.

- `README.md`: what it is and the install.
- `docs/workshop.md`: the model, security, rows, live, list, bell, API, releases.
- `docs/host.md`: the exact contract with a host app.
- `docs/agent.md`: running the agent, and its non-negotiable rules.
- `docs/client.md`: the client half.

## Rules

- **The wire is a contract.** Routes, JSON shapes and key order, channel
  topics and events, status codes, error sentences, limits and the exit
  codes of `bin/workshop` change only on purpose, in the same change as
  the docs that state them and the client that reads them.
- **One rule decides who enters**: `Workshop.Rules.enter/1`. Every door,
  handler, the channel and the host's page ask it. For anybody else every
  door answers exactly as an unknown address does. Never add a door that
  skips it, and never answer a stranger with a 403, 401 or 429.
- **Decisions are pure; IO is `Workshop.Store`.** Handlers reach IO only
  through `@store` (so the tests can stub it). Nothing that decides
  anything exists twice.
- **Text is text.** Nothing from a request names an author; nothing is
  ever parsed as HTML; files are known by their bytes.
- **Migrations are expand-only.** A new version is a new
  `Workshop.Migrations.V<n>`; never edit a shipped one.
- **Tests first, from the docs.** A rule comes from `docs/`, never from
  the code. Port or write the test before the change.
- `bin/check` must pass before a commit: format, compile with warnings as
  errors, the tests.
- **This repo is public.** No person's name, email, host app name or
  domain, ticket id, local path or secret. Write "the host app", "an
  owner", "a member". No emojis. The one exception is the feature itself:
  the reaction set, defined once in `Workshop.Rules.reactions/0` (written
  as escapes) and copied only into tests.
- **Who the agent is, is `Workshop.Handlers.Agent.admit/4`**: the
  deployer (the configured token) or an active builder (a minted token,
  by its sha256). A builder is refused (403) at every door that approves
  or ships and in every thread it does not own, and reads no approval
  facts. Every agent route names the kinds it admits
  (`workshop_agent_kinds`); one that names none is the deployer's alone,
  and a test fails on it (docs/workshop.md, "Agents").
- **A token appears in one answer.** Only `POST agents/mine` (an owner's
  own) and `POST agents/reveal` (a member's, approved, minted then) make
  one, and only that answer carries it: never stored in clear, logged,
  broadcast, put in a URL or a bell note (`my_agent_test.exs` holds it).
- **An owner's bot token is never answered.** Only `POST telegram/token`
  reads one; it is sealed at rest, wrapped in `Workshop.Telegram.Secret`
  in memory, and never in an answer, a broadcast, a log line or an
  error's message (`telegram_test.exs` holds it). What Telegram is sent
  is a bell entry the owner could read, made only through
  `Workshop.Bell.rang/1` (docs/workshop.md, "Telegram").
- **Asides are never the agent's.** A message that tags a person is an
  aside: every agent door, `bin/workshop` with them, leaves it out
  (docs/workshop.md, "Asides"). A new agent-facing read must too, with a
  test; reactions and typing never reach the agent either.
- Never print, log or commit an agent token (a minted one is printed once,
  by the operator task that mints it, and stored only as its sha256). The dev token a host sets is
  in the host's `config/dev.exs`, never here.
