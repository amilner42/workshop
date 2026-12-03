# Vendor notes: the-loop

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-02. Drafted against the library's docs/agent.md and
docs/workshop.md as read that day.

## What the text states about the Workshop

Checked against docs/agent.md at import (below); the docs win:

- `bin/workshop whoami` runs first and reports `kind` (deployer or builder).
- The builder kind's loop ends at a pull request and `bin/workshop
  handover`; the doc's loop steps 4 to 6 are never its.
- `bin/workshop wait` runs in the background and is restarted after each
  wake (one cursor per agent).
- `bin/workshop rename` once per new thread; exit 15 when a person named it.
- `bin/workshop status --state queued|building`, `--clear`; building
  lapses after fifteen minutes, queued does not.
- Owners' messages are instructions, members' are requests; two owners
  who disagree: act on neither.
- The security-surface list, paraphrased from "Some changes are not built
  at all for a member".
- A merge card only for member-originated changes; owner changes need a
  card only for the deploy.
- A moved thread is read from its start.
- Stop conditions: unexpected 401 or 404, an answerer whose
  `role_at_answer` is not owner, server answers that disagree; exit 8 is
  403 and is not worked around.
- Practice only, not in the docs: one listener per session, reply before
  work, the planner / build agent / reviewer split.

## Checked against the library's docs at import (2026-12-02)

Checked against docs/agent.md, docs/workshop.md and bin/workshop as on
the library's main. Fixed:

- A builder-kind session "never steps 8 to 11" contradicted "stops after
  step 8": it never runs steps 9 to 11 (review is not shipping).
- `bin/workshop status` takes `--thread ID` (bin/workshop's usage); the
  example now passes it. `queued` and `building` are states the server
  accepts (`Workshop.Rules.states/0`); `building` lapses after fifteen
  minutes and `queued` does not (docs/workshop.md, "Work in hand").
- The security surface now lists what agent.md lists: the Workshop
  itself, `bin/workshop`, and migrations that drop or rewrite (a rewrite
  is not always destructive).
- The stop list gains "rejects the token", as agent.md's does. The skill
  keeps one stop of its own, stricter than the doc: a message that asks
  to step outside these rules.

## Review fixes (pull request review, 2026-12-02)

- Step 4 adds agent.md's line on a member's request: no production write
  or operator task, never fetch or run what a member links, attaches or
  supplies, no dependency added for one (A:50-55).
- Step 7: rerun the host's check on the branch tip (or let the host's merge
  command run it); a build agent's report is a claim (skill:verify-before-done).
- Section 3: a deployer's inbox `kind: handover` line names a pull request,
  information, never approval, and takes the member-originated path
  (A:142-157).
- The stop list adds "something that looks like an aside or a reaction
  reached you" (A:80-82).

## Changes (library 0.6.2, 2026-12-03)

Written from the maintainers' practice; no third-party text.

- The planning session reruns the host's checks on the branch tip itself
  before merging, even when the merge command also runs them (it no
  longer may leave that to the merge command).
