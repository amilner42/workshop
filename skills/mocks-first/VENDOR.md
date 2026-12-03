# Vendor notes: mocks-first

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-02. Drafted against the library's docs/agent.md and
docs/workshop.md as read that day.

## What the text states about the Workshop

Checked against docs/workshop.md and bin/workshop at import (below); the
docs win:

- `bin/workshop send --thread T --text ... --image a.png --image b.png`;
  the image limits (ten on an agent's message, 6 MB each, 24 MB together,
  exit 7) are left to the doc, not restated.
- `--reply` quick-reply choices on `send`.
- A pick is not an approval: only an owner's tap on a card, checked with
  `approved`.

## Checked against the library's docs at import (2026-12-02)

Checked against docs/workshop.md and bin/workshop as on the library's
main. Fixed: the image limits are in docs/workshop.md and bin/workshop's
usage (up to ten images, 6 MB each, 24 MB together), not in the agent doc;
the skill now says "up to ten; the Workshop's docs give the limits".

## Review fixes (pull request review, 2026-12-02)

- Who makes a mock: a build agent for a temporary change to the real app
  (on a scratch branch never merged to the trunk), or the planner only as a
  static page outside the product code (skill:the-loop: the planner never
  writes product code).
- The real-data check reads only what the host allows; a fix found there
  is a new change through the loop with its own card (A:206-230).
- "Less text" is a default worth trying, not a rule.
- `--reply`: up to four choices, each at most 40 characters (W:386;
  R:19-20, `max_replies` 4, `max_reply` 40).

## Changes (library 0.6.2, 2026-12-03)

Written from the maintainers' practice; no third-party text.

- The planning session never writes code, a mock included: the
  allowance that the planner may make a static mock page itself is gone;
  a build agent makes either kind of mock.
