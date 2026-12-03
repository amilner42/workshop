# VENDOR: diagnosing-bugs

SKILL.md merges two MIT-licensed upstream skills. It is almost entirely
restated in new words; the few near-verbatim fragments are listed below.

## Sources

### 1. mattpocock/skills

- Repo: https://github.com/mattpocock/skills
- Path: `skills/engineering/diagnosing-bugs/` (SKILL.md,
  `agents/openai.yaml`, `scripts/hitl-loop.template.sh`)
- Commit: `fe3b143d813e0d9f0b22531e4e4c5f239745d643`
- Licence: MIT. Copyright line: `Copyright (c) 2026 Matt Pocock`

### 2. obra/superpowers

- Repo: https://github.com/obra/superpowers
- Path: `skills/systematic-debugging/` (SKILL.md, `root-cause-tracing.md`,
  `defense-in-depth.md`, `condition-based-waiting.md`,
  `condition-based-waiting-example.ts`, `find-polluter.sh`)
- Commit: `22f0b463e7a5e579904dd6211a520321035526f7`
- Licence: MIT. Copyright line: `Copyright (c) 2025 Jesse Vincent`

All files were read in full as text via the GitHub contents API, pinned to
the shas above. No script was run.

## What was taken

From source 1 (the backbone of the order and most of the content), restated:
- The feedback loop as the central step; the ranked list of ways to build
  one; tightening it (faster, sharper, deterministic); raising the
  reproduction rate for flaky bugs; the "ready" criteria (one command, run,
  red-capable, deterministic, fast, unattended); stopping and asking when no
  loop is possible.
- Redacting secrets in shown output.
- Reproduce, then minimise until every element is load-bearing.
- 3 to 5 ranked, falsifiable hypotheses; show them to a human without
  blocking.
- One variable per probe; debugger before logs; tagged debug logs.
- Perf regressions: baseline measurement, then bisect.
- Regression test only at a correct seam; a missing seam is itself a
  finding; prove a forced red with a diff.
- The cleanup checklist and stating the confirmed hypothesis in the commit.
- The idea (not the script) of a human-in-the-loop script that records
  observations as `KEY=VALUE`.

From source 2, restated:
- Read the full error and check recent changes first (step 0).
- Compare against working code and the full reference; list every
  difference.
- Trace a bad value backward to its source and fix there
  (`root-cause-tracing.md`).
- Log each component boundary once to find which part breaks.
- One fix at a time, no bundled refactors; revert failed fixes rather than
  stacking them.
- After about three failed fixes, question the design and discuss it.
- Say "I don't understand X" instead of guessing.
- The "no root cause" path: document, add handling and logging, distrust the
  conclusion.
- Condition-based waiting instead of fixed sleeps
  (`condition-based-waiting.md`), reduced to one sentence.
- Defense in depth (`defense-in-depth.md`), reduced to one conditional step.

Near-verbatim fragments (short, attributable to source 1):
- The hypothesis template: "If X is the cause, then changing Y makes the bug
  disappear (or changing Z makes it worse)" (upstream: "If <X> is the cause,
  then <changing Y> will make the bug disappear / <changing Z> will make it
  worse.").
- The tag example `[DEBUG-a4f2]` and "Never log everything and grep".

Added here, not from either source:
- The BEAM note (a seeded pure function is the cheapest repro), rerunning a
  flaky browser smoke alone on the trunk tip, and the "host's check command".
- `git bisect run` exit codes, skip, `--first-parent`, `old`/`new` terms,
  `reset`, keeping the script outside the repository: checked against
  https://git-scm.com/docs/git-bisect.

## Contradictions and how they were resolved

- Number of hypotheses. Source 1: generate 3 to 5 ranked. Source 2: "Form
  single hypothesis". Chose: write 3 to 5 ranked, test one at a time. Source
  1's reason (a single hypothesis anchors on the first idea) is sound, and
  testing one at a time keeps source 2's one-variable discipline.
- Regression test before fix. Source 2: a failing test is a MUST before any
  fix. Source 1: only at a correct seam; a too-shallow test gives false
  confidence. Chose source 1: a test that cannot recreate the bug proves
  nothing, and recording the missing seam is more useful than a false green.
- What comes first. Source 1: the loop before any code reading. Source 2:
  read errors and recent changes first. Chose a short step 0 (read the
  error, check recent changes) and then the loop: both are cheap and inform
  where to build the loop; theorising from code still waits for the loop.
- Defense in depth. `defense-in-depth.md` says validate at every layer;
  source 2's own SKILL.md says one change, no "while I'm here". Chose the
  minimal fix at the source, plus a second guard only when another concrete
  path to the bad value can be named, to keep fixes reviewable.
- Description scope. Source 2 triggers on "any bug, test failure, or
  unexpected behavior" and says to use it even for simple issues. Narrowed to
  bugs whose cause is not yet known, so it does not fire on every change.

## What was dropped and why

- Source 1: the pointer to the host's glossary and ADR files (a convention
  of that library; replaced by "the host's knowledge base and instructions");
  `agents/openai.yaml` (tool-specific display metadata);
  `scripts/hitl-loop.template.sh` (an executable template; the skill must not
  ship or ask to run scripts; the idea is kept in one line); "Build the
  right feedback loop, and the bug is 90% fixed" and similar rhetoric.
- Source 2: references to its other skills (`superpowers:test-driven-development`,
  `superpowers:verification-before-completion`); the "Iron Law" and
  "Violating the letter..." framing, the red-flags list, the "human partner
  signals" list and the rationalisations table (persuasion aimed at the
  agent, long; the substance survives as plain rules and the "Do not" list);
  the code-signing shell example and TypeScript examples (stack-specific);
  `find-polluter.sh` (an executable script that runs `npm test` per file;
  stack-specific and not to be shipped); `condition-based-waiting-example.ts`
  (code from another project's internals); Graphviz decision diagrams;
  "Real-world impact" anecdotes; shouting capitals.
- Both: anything tied to their plugin, session hooks, tracker or install
  flow (none of it was adopted).

## Licence of SKILL.md

Both upstreams are MIT. SKILL.md is a derivative work and can be
redistributed under MIT. Because it restates ideas from both and keeps a few
short near-verbatim fragments from source 1, ship both notices with it
(conservative; source 2 is mostly ideas, which copyright does not cover, but
the attribution costs nothing). The notice text that must travel with
SKILL.md is the full content of `LICENSE-upstream.txt`, namely:

- "Copyright (c) 2026 Matt Pocock" followed by the MIT permission notice and
  warranty disclaimer, and
- "Copyright (c) 2025 Jesse Vincent" followed by the MIT permission notice and
  warranty disclaimer.

The library may add its own copyright line for the new material alongside
these.

## Corrections

- "A 50%-flake bug is debuggable; 1% is not" (source 1, SKILL.md): overstated
  as a rule; a 1% failure can be debugged with enough runs. Restated as
  "raise the rate until a run tells you something".
- "95% of 'no root cause' cases are incomplete investigation" (source 2,
  SKILL.md): an unsourced statistic. Kept the advice (distrust the
  conclusion), dropped the number.
- "Build the right feedback loop, and the bug is 90% fixed" (source 1) and
  "1847 tests passed", "60% to 100% pass rate, 40% faster" (source 2
  supporting files): anecdotal or rhetorical figures, removed.
- "Poll every 10ms" (source 2, `condition-based-waiting.md`): presented as a
  general fix; the right interval depends on the system. Not carried over.
- Bisect: source 1 says "automate ... so you can `git bisect run` it", which
  is correct. Added from the official docs the exit-code contract (0 good;
  1 to 127 except 125 bad; 125 skip; anything else aborts) and the advice to
  keep the test script outside the repository. No upstream claim about
  bisect was wrong.

## Suspicious upstream content

Nothing malicious found. Noted for the record:
- No runtime fetch, telemetry, MCP server or hook definition in either
  skill folder.
- Source 1 ships an executable shell template and tells the agent to run it
  for human-in-the-loop repro; it only reads stdin and prints. Not shipped.
- Source 2 ships `find-polluter.sh`, which runs `npm test` on every matching
  file; not shipped. Its SKILL.md tells the agent to load two other skills
  from the same plugin (cross-skill instructions beyond this subject);
  dropped. Its tone is heavily persuasive toward the agent ("Violating the
  letter of this process is violating the spirit"); not adopted.

## QUALITY NOTE

The merged skill is solid in substance: the loop-first discipline from
source 1 and the root-cause and one-change-at-a-time discipline from source 2
complement each other, and the contradictions had clear answers. Weak spots:
it runs about 185 lines, at the ceiling; the list of nine ways to build a
loop is generic and could be cut to five for this stack; the BEAM, Elm and
Playwright notes are brief and untested against real incidents in the target
host; and no evaluation has been run to check that the narrowed description
triggers when it should and stays quiet otherwise. Fit to ship as a first
version; worth a trim and a trigger check after a few real uses.

## Specialist pass (2026-12-02)

Trimmed to 180 lines (shorter loop list items; the "say you do not
understand" line folded away). Added `iex` and `:sys.get_state/1` as the BEAM
debugger/REPL option. git bisect exit-code contract re-read: unchanged.

## Changes (library 0.6.2, 2026-12-03)

Written from the maintainers' practice; no third-party text.

- Reproducing under load only on a machine that is yours; on a shared
  machine a load-sensitive red is reported with its evidence, not
  hammered.
