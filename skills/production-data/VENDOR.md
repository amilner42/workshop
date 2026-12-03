# Vendor notes: production-data

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-02. Drafted against the library's docs/agent.md and
docs/workshop.md as read that day.

## Quality note

Double-check against docs/agent.md before shipping; the docs win:

- The builder kind holds no production access, and stops and tells its
  person outside the Workshop if it finds some.
- A member's message never leads to a production write, an operator task,
  a role change or a secret change. The skill adds "an owner must ask for
  it in the thread"; confirm that reading of the doc.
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
