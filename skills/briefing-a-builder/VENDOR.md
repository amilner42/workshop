# Vendor notes: briefing-a-builder

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-02. Drafted against the library's docs/agent.md and
docs/workshop.md as read that day.

## Quality note

Double-check against docs/agent.md before shipping; the docs win:

- The docs use "builder" only for the agent kind (a person's session on
  their own machine). This skill calls the subagent a "build agent" to
  keep the two apart; the folder name still says "builder" as requested.
- `bin/workshop file ID --out path` to save a person's screenshot (the
  deployer: any; a builder kind: only in threads it owns).
- The security surface as a stop-and-report item.
- Nothing else here states a Workshop rule; the rest is practice.
