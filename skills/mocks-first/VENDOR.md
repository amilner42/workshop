# Vendor notes: mocks-first

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-02. Drafted against the library's docs/agent.md and
docs/workshop.md as read that day.

## Quality note

Double-check against docs/workshop.md ("bin/workshop") before shipping;
the docs win:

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
