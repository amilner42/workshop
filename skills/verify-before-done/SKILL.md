---
name: verify-before-done
description: Use right before you report a task done, a bug fixed, tests passing, a build green or a PR ready, and before you commit or hand work back. Not for mid-exploration notes.
---

# Verify before done

A claim about the state of the work needs evidence from this session, gathered
on the tree you are about to hand over. No evidence, no claim.

## The check

Before you write "done", "fixed", "passes" or anything that means the same:

1. Name the claim, and the command or observation that would prove it.
2. Run it now, on the final tree: after your last edit, in full, not a subset
   chosen to be quick unless the host says a subset is the check.
3. Read the output. Note the exit status and the count of failures, skips and
   warnings. Do not skim for the word "passed".
4. Compare it with the claim. If it agrees, state the claim with the evidence.
   If it does not, state what is actually true.

The host's instructions decide which checks a change needs (its check command,
its gate command, which browser smokes, which screen sizes). Follow them; this
skill only says a claim must rest on having done them.

## What counts as evidence

| Claim | Evidence | Not evidence |
|---|---|---|
| Tests pass | The test command run after the last edit: exit 0, 0 failures | An earlier run; "should pass" |
| Build or compile is clean | The build run now: exit 0, warnings read | A formatter or linter passing |
| Bug fixed | The original reproduction, run again, now behaves correctly | The code changed; the theory fits |
| Regression test guards the bug | It fails with the fix removed and passes with it restored | It passes once |
| UI change works or fits | A screenshot you opened and looked at, at each width the host requires (phone widths included) | The template compiles; a smoke passed without looking |
| Browser flow works | The smoke script run against a server started for it, output read | A unit test of the handler |
| Delegated work is done | The diff read, and the checks above run yourself | A subagent's report of success |
| Requirements met | Each item of the request or plan checked off against the result | The tests are green |

A typecheck proves the types line up, not that the behaviour is right. A diff
proves something changed, not that it is correct.

## Regression tests

To show a test guards the bug: run it with the fix (pass), take the fix out
without a shared stash: use a temporary commit or a scratch copy (it must fail,
for the reason you expect), put the fix back (pass). Do this without disturbing
anyone else's work in the checkout. A test that was never seen failing proves
little.

## Reporting

- Quote the command and the result that matters ("`<check command>`: exit 0,
  412 tests, 0 failures").
- Say plainly what you did not verify and why: a suite you did not run, a
  width you did not screenshot, a path you could not reproduce. "Not
  verified: X" is for what could not be run, never for a red you saw;
  silence about X is not a report.
- A failing check outside your change is still yours: run it alone on the
  trunk's tip and report what it did there.
- If a check is red, the work is not done. Report the failure, not a
  qualified success.

## Do not

- Say "done", "fixed" or "working" before running the check, including as a
  passing remark or in a commit message.
- Reuse a result from before your last edit.
- Pass on a subagent's or tool's "success" without checking the result.
- Let "should", "probably" or "looks right" stand in for a result.
- Treat one check as another (lint for build, typecheck for behaviour,
  tests for requirements).
- Narrow the run to the part that passes and report it as the whole.
