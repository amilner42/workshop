# Vendor notes: knowledge-base

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-10. Drafted against the library's docs/agent.md and
docs/workshop.md ("Docs in the chat") as they stand in 0.13.0.

## What the text states about the Workshop

Checked against docs/workshop.md and bin/workshop at 0.13.0; the docs win:

- `bin/workshop docs --q` answers `answers` (docs whose questions hold every
  word of the search, each with the question matched) before `docs`.
- `#doc:<slug>`, `#view:<slug>` and `#query:<name>` in a message's words
  are chips on people's pages with the current title.
- `doc question add|remove SLUG --text --why [--thread T]`; at most 20
  questions a doc, each one line of at most 140 characters.
- `doc new|put|edit ... --thread T` records a quiet line in that thread.
- `send --chart NAME [--chart-type line|bar|table] [--x COL] [--y COL]`
  appends a chart block; at most three charts draw in a message.
- A chart in a message runs under each viewer's own run budget.

## Verified

The commands above were run by the library's tests
(test/bin_workshop_test.exs, "docs in the chat").
