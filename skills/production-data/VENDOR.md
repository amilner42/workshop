# Vendor notes: production-data

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-02. Drafted against the library's docs/agent.md and
docs/workshop.md as read that day.

## What the text states about the Workshop

Checked against docs/agent.md at import (below); the docs win:

- The builder kind holds no production access, and stops and tells its
  person outside the Workshop if it finds some.
- A member's message never leads to a production write, an operator task,
  a role change, or a secret or config change (A:50-55); resolved at
  import, below.
- The list of production writes that each need their own card.
- Never read or print `workshop.env` or the token; `bin/workshop` reads it.
- No personal data, emails or secrets in a thread: members read
  everything.

## Checked against the library's docs at import (2026-12-02)

Checked against docs/agent.md, docs/workshop.md and bin/workshop as on
the library's main. Fixed:

- A member's message leads to no production write, operator task, role
  change, or secret or config change (agent.md); "config" was missing.
- The draft's "an owner must ask for it in the thread" is not in the doc:
  an owner's message is an instruction wherever the owner gives it, and
  every production write needs its own card an owner approves. Now: only
  an owner can ask for it, and then it needs its own card.
- The list of production writes gains "merging a member-originated
  change", as agent.md's does.

## Review fixes (pull request review, 2026-12-02)

- A read the host does not allow is not this session's to make: ask an
  owner (was "everything else is a write").
- Exports for a build agent come from the deployer session, the only one
  that may touch production (A:128-132; was "planner").
- A `DELETE` on a product table only exactly as an owner's card names it.
- A card's ref: 1 to 64 letters, digits or `-_.:/#@` (R:273-279), named as
  the host's instructions say; "a ref names one card forever (a unique
  index)" (A:202-204).
- Choosing tooling history over product data is a recommendation; the
  owner decides, and a deletion is its own carded production write
  (A:206-210).
- Description: "plan or ship a migration".

## Review fixes, confirming pass (2026-12-02)

- The "Do not" line on destructive statements carries the same exception
  as section 3: exactly as an owner's card names it.

## Changes (library 0.6.2, 2026-12-03)

Written from the maintainers' practice; no third-party text.

- "Up, down, up" does not apply where a host's migrations are
  expand-only with a no-op down (the Workshop's own host migrations are);
  what replaces it is the migration applied to a copy with the previous
  release's code still running against it.
