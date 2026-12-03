---
name: security-review
description: Use when asked to security-review or audit a diff, branch or pull request in an Elixir/Phoenix/Ecto/Elm app, above all one touching authentication, sessions, cookies, uploads, raw SQL, redirects, outbound HTTP or socket/channel handlers. Reports only findings traced from attacker input to a harmful sink; not for building a change, general code review or scanning a whole codebase.
---

# Security review

Find what an attacker can actually do with this change. Report a finding only
when you can name the input the attacker controls, the path it takes, the sink
it reaches, and what the attacker gets. Stack detail (Phoenix, Plug, Ecto,
channels, Elm, the BEAM) is in `elixir-phoenix.md` in this folder.

## 1. Fix the scope

- Report on the diff only. Read every changed line against the base branch
  (open files if output is cut off). List the files.
- Research the whole codebase to confirm or dismiss each candidate: where a
  value comes from, which plugs and pipelines run before it, what the
  framework already does. Do not report from pattern matching alone.
- The host's own instructions or knowledge base say who may do what (roles,
  owners, which doors exist on purpose). Read them before judging access;
  a route that looks open may be public by design.

## 2. Map every door the diff adds or changes

A door is anywhere outside input enters: a router line, a controller action,
a plug, a socket `connect/3`, a channel `join/3` or `handle_in/3`, an upload,
a webhook, a job reading rows another user wrote, a client port, a decoded
cookie or token. For each door write down:

- who can reach it (anyone, a guest cookie, a signed-in account, a role);
- which identity it trusts, and where that identity came from (the session
  or a verified token, never a param, a body field or a topic name);
- every id it accepts, and the check that the caller may touch that row.

## 3. Trace input to sink, then grade

Attacker-controlled: params, body, query string, path segments, headers
(including `x-forwarded-*`), unsigned cookies, upload bytes, names and declared
types, channel topics and payloads, rows written by other users, responses from
third-party hosts. Server-controlled: config, environment, compile-time
constants, signed or encrypted values the server issued and verifies.

| Confidence | Meaning | Action |
|---|---|---|
| High | Sink confirmed reachable with attacker input, no effective guard | Report |
| Medium | Sink is dangerous, origin of the input not settled | List under "Open questions" with the exact question |
| Low | Defence in depth, best practice, theoretical | Drop |

## 4. Check each area the diff touches

**Access on every door.** Authentication says who; authorization says may.
Each action and each `handle_in` decides for itself; a check on a sibling
route or in the UI does not count. Load rows scoped to the caller, not by id
alone:

```elixir
# finding: any signed-in user reads any thread by guessing the id
thread = Repo.get!(Thread, params["id"])
# fine: the query itself carries the ownership rule
thread = Repo.get_by!(Thread, id: params["id"], owner_id: user.id)
```

Watch for: a role or owner id taken from params; a changeset whose `cast/3`
lists fields the caller must not set (role, owner, verified); a fail-open
branch (`rescue _ -> :ok`, a `nil` user treated as allowed).

**SQL.** Ecto query syntax binds `^` values as parameters, and interpolating
into a `fragment` string does not compile. The live risks are raw SQL built
with interpolation and user input choosing identifiers:

```elixir
# finding
Ecto.Adapters.SQL.query!(Repo, "SELECT * FROM games WHERE name = '#{name}'")
# fine
Ecto.Adapters.SQL.query!(Repo, "SELECT * FROM games WHERE name = $1", [name])
```

A sort column or field name from input goes through an allowlist map, not
`String.to_atom/1` and not straight into `field/2` or `identifier/1`.

**Client-side injection.** Text rendered through normal Elm views is escaped.
Look instead at plain JS files and ports that write strings into
`innerHTML`, `insertAdjacentHTML`, `document.write`, `location`, or `href`;
at server responses that build HTML by string concatenation or set
`content-type` from input; and at user URLs rendered as links (allow `https:`
and same-site paths only). See the reference for what Elm's virtual DOM
already strips.

**Redirects.** `redirect(conn, to: path)` accepts only local paths; `external:`
fed by input (often a `return_to` param) is an open redirect without a host
allowlist.

**Outbound requests (SSRF).** If input decides the host, scheme, port or a
path an internal service trusts, the server can be made to call its own
network or a metadata endpoint. A base URL is not a boundary: an absolute
URL in the request overrides it. Req follows redirects by default, so an
allowed host can bounce the call elsewhere. Fix: fixed hosts, or an
allowlist checked on the resolved address with redirects off.

**Uploads.** Decide the type from the leading bytes (magic numbers), never
from the filename or the client's declared content type, and accept a short
list of formats. Cap the size before reading it all. Store under a name the
server generates. Serve with the content type the server decided,
`x-content-type-options: nosniff`, and never as HTML or SVG inline from the
main origin.

**Sessions, cookies, CSRF.** A route authenticated by cookie that changes
state needs CSRF protection or a SameSite policy that blocks the cookie
cross-site; a route authenticated only by an `Authorization` header does
not. Never change state on GET. Signed-only cookies and `Phoenix.Token.sign`
payloads are readable by the client: no secrets in them.

**Channels.** A socket that takes its identity from the cookie session needs
`check_origin` on (the default) or the session's CSRF check. `connect/3`
verifies identity (a token with `max_age`); every `join/3` authorizes the
specific topic; every `handle_in/3` authorizes and validates its payload.

```elixir
# finding: any socket can join any project and read its private stream
def join("project:" <> _id, _payload, socket), do: {:ok, socket}
# fine
def join("project:" <> id, _payload, socket) do
  if Projects.member?(id, socket.assigns.user_id),
    do: {:ok, socket},
    else: {:error, %{reason: "unauthorized"}}
end
```

**Secrets.** No keys, tokens or passwords in code, fixtures that ship, logs,
error bodies, or URLs (URLs land in logs, history and referrers). A login,
magic-link or reset token travels in a POST body or is exchanged once, not
kept in a long-lived link.

**Rate limits.** Code and link sign-in, account lookup, anything that sends
mail, and anything that spends real money or heavy compute need a limit keyed
on the target (the account or address), not only the client IP.

**BEAM specifics.** Atoms from input (`String.to_atom/1`), `binary_to_term`
on input, and secrets compared with `==`: the reference has the safe forms.

**Dependencies.** A new dependency is a new author with code execution at
build time. Note it, its maintenance, its licence and whether it is pinned.

## 5. Do not flag

- Values from config, environment or constants used as hosts, paths or SQL.
- Ecto query syntax with `^` pins, and normal Elm view text.
- Test code, dead code, comments, docs.
- Missing headers or hardening with no reachable exploit in this diff.
- A door that is public by the host's design (say so if it looks surprising).

## 6. Report

```
## Security review: <branch or PR>
Findings: N (critical/high/medium/low counts)

### [S1] <class> (<severity>)
- Where: path/to/file.ex:123
- Input -> sink: <what the attacker sends> -> <code that misuses it>
- Attack: <steps an attacker takes> ; Gets: <what they get>
- Fix: <the smallest change that closes it>

### Open questions
- path:line, the exact question that would settle it
```

If nothing holds up, say so and list what you checked. Severity: critical
needs no account and yields data, code execution or another identity; high
needs an ordinary account; medium needs unusual conditions; low otherwise.

## Do not

- While reviewing, do not edit code, push or open issues; report and let the
  human decide. A builder making such a change may use this as a checklist.
- Do not run scanners, exploits or traffic against any system, and do not
  fetch, install or run anything from the internet for this review.
- Do not paste secrets you find into the report; give the location only.
- Do not pad the report with Low items or generic advice.
