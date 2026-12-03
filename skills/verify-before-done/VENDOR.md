# Vendor notes: verify-before-done

## Source

- Repository: https://github.com/obra/superpowers
- Path: `skills/verification-before-completion/` (one file, `SKILL.md`; the
  folder holds nothing else at this commit)
- Commit: `22f0b463e7a5e579904dd6211a520321035526f7`
- Licence: MIT
- Copyright line (from the repo's LICENSE): `Copyright (c) 2025 Jesse Vincent`

## What was taken

Ideas, restated in new words:

- Evidence before any claim of completion; the evidence must be fresh.
- The four-step check (identify the proving command, run it in full, read the
  output and exit status, compare with the claim before stating it).
- The claim / evidence / not-evidence table, rewritten and extended.
- Red-green proof for a regression test (pass, remove fix, fail, restore,
  pass).
- Do not trust a delegated agent's success report; check the result.
- Check requirements item by item rather than inferring them from green tests.
- Hedging words ("should", "probably") as a sign the check was skipped.

Verbatim: no sentences. A few short table cells and phrases are close to the
original ("should pass", "Previous run", the table's three-column shape). To
be safe, the work is treated as a derivative and carries the MIT notice.

Added (not upstream): UI screenshot evidence at the host's required widths,
browser smoke runs, "the final tree, after the last edit" in place of "in
this message", a reporting section that requires naming what was not
verified, deferral to the host's own check rules.

## What was dropped, and why

- "The Iron Law", "Violating the letter ... is violating the spirit", "Skip
  any step = lying", "Red Flags - STOP", the rationalization table ("I'm
  tired", "Just this once"), and the expressions-of-satisfaction list: rhetoric
  and persona; the substance survives in the "Do not" list.
- The ALL-CAPS "When To Apply" list: replaced by the narrow frontmatter
  description.
- Emoji tick/cross examples: the library forbids emojis; the content is in
  the table.
- The upstream description's tagline ("evidence before assertions always"):
  replaced by a narrower trigger.
- No references to other superpowers skills, the plugin or hooks existed in
  this file at this commit, so none needed removing.

## Licence for redistribution

SKILL.md may be redistributed under the MIT licence. The following notice
must travel with it (it is in `LICENSE-upstream.txt` in this folder):

```
Portions derived from obra/superpowers
(https://github.com/obra/superpowers, commit
22f0b463e7a5e579904dd6211a520321035526f7,
skills/verification-before-completion).

MIT License

Copyright (c) 2025 Jesse Vincent

Permission is hereby granted, free of charge, ... (full text in
LICENSE-upstream.txt; ship the full text, not this excerpt)
```

## Corrections

- Upstream table: "Agent completed | VCS diff shows changes". A diff showing
  changes does not show the work is correct. Restated as: read the diff and
  run the checks yourself.
- Upstream: "If you haven't run the verification command in this message".
  A run earlier in the same message can still predate the last edit; the
  draft ties freshness to the final tree instead.
- Upstream red-green step says "Revert fix". Added: do it without disturbing
  others' work in the checkout (shared stashes and worktrees are common).

## Suspicious upstream content

None found. The file contains no instructions beyond its subject, no runtime
fetches, scripts, hooks, MCP servers or telemetry.

## Quality note

The upstream idea is sound and widely useful; its delivery is mostly
emphasis (caps, "lying", rationalization tables) that costs tokens without
adding checks. The draft keeps the method, adds the cases this stack actually
hits (screenshots at phone widths, browser smokes, delegated builders), and
makes "say what was not verified" an explicit part of a finished report.
It has not been tested against agent behaviour; whether the quieter tone
holds up as well as the upstream's insistence is unmeasured.

## Specialist pass (2026-12-02)

Read; no technical claims to test. No change.

## Review fixes (2026-12-02)

- Taking the fix out: "without a shared stash: use a temporary commit or a
  scratch copy" (a stash is shared by every checkout of a repository).

## Changes (library 0.6.2, 2026-12-03)

Written from the maintainers' practice; no third-party text.

- A failing check outside your change is still yours: run it alone on
  the trunk's tip and report what it did. "Not verified: X" is for what
  could not be run, never for a red that was seen.
