---
name: diagnosing-bugs
description: Use when a bug, failing test, flaky test or performance regression has a cause that is not yet known, before proposing any fix. Not for planned feature work or a change whose fix is already understood.
---

# Diagnosing bugs

Find the cause before you change the code. The order is: read the evidence,
build a loop that fails on this bug, shrink it, form hypotheses, test them one
at a time, fix the root cause behind a regression test, clean up, report.
Skip a step only when you can say why, and say it in the report.

## 0. Read what you already have

- Read the whole error, warning and stack trace. Note file paths, line
  numbers, error codes and the first frame in your own code.
- Check what changed recently: the diff, recent commits on the trunk,
  dependency and config changes, environment differences (local vs CI vs
  production).
- Look in the host's knowledge base and instructions for how to run tests,
  seed data and start a server on a port of your own.

Redact as you go. Write `<REDACTED>` in place of any secret in commands,
output or captured artifacts you show; pass credentials through environment
variables so they never appear in a command line; quote only the lines of a
log or request that carry the signal.

## 1. Build a feedback loop that goes red on this bug

This is most of the work. With a fast pass/fail signal for the bug, every
later step is mechanical; without one, reading code produces guesses.

Ways to get one, cheapest first:

1. A failing test at the seam that reaches the bug. On the BEAM, a pure,
   seeded function called from a unit test is the cheapest repro there is;
   prefer it to a browser whenever the bug lives in logic.
2. A script against a dev server on your own port (HTTP request, channel
   message) asserting on the response.
3. A CLI or task invocation with a fixture input, diffed against known-good
   output.
4. A headless browser script (for example a Playwright smoke) that drives the
   UI and asserts on the DOM, console or network.
5. A captured request, payload or event log replayed through the code path.
6. A throwaway harness: the smallest subset of the system that reaches the bug.
7. A property or fuzz loop for "sometimes wrong": stop on the first failure,
   keep the seed.
8. A differential loop: the same input through old and new versions, diffed.
9. Last, a script that walks a person through each step and records what
   they saw as `KEY=VALUE` lines you can read.

Then tighten it:

- Faster: skip unrelated setup, narrow the test scope, reuse fixtures.
- Sharper: assert on the exact symptom, not "did not crash".
- Deterministic: pin the clock, fix the random seed, isolate the database
  and filesystem, stub the network.

Non-deterministic bugs: aim for a higher reproduction rate, not a perfect
repro. Run the trigger many times, in parallel, under load; narrow timing
windows. Raise the rate until a run tells you something. Load only a
machine that is yours: on a shared machine, a red that comes and goes with
load is reported with its evidence (the log, the load at the time), not
hammered.

A flaky browser smoke: rerun it alone on the tip of the trunk before you
suspect your diff. Red on the trunk tip is an existing bug to report with
the log; green on the tip makes your change the suspect. If the test sleeps
for a fixed time, suspect the sleep first: wait for the condition (an
element, an event, a row) with a timeout and a clear message instead.

The loop is ready when you can name one command, already run at least once
with its output shown, that:

- drives the real code path and asserts the reported symptom, so it can go
  red on this bug and green once fixed;
- gives the same verdict every run (or a stated, high failure rate);
- runs in seconds, not minutes;
- runs unattended.

If you cannot build one, stop and say so: list what you tried, and ask for
access to an environment that reproduces it, a redacted captured artifact
(log, request dump, recording with timestamps), or permission to add
temporary instrumentation. Do not hypothesise without a loop.

## 2. Reproduce, then minimise

- Run the loop and watch it go red. Confirm it is the failure that was
  reported, not a nearby one; the wrong bug gets the wrong fix.
- Record the exact symptom (message, wrong value, timing) to check the fix
  against later.
- Shrink: remove inputs, callers, config, data and steps one at a time,
  rerunning after each cut. Stop when removing any remaining element turns
  the loop green. The minimal case narrows the hypotheses and becomes the
  regression test.

If the bug appeared between two known states, bisect instead of reading
history by hand. `git bisect start <bad> <good>` then `git bisect run
<script>`: the script exits 0 for good, 1 to 127 except 125 for bad, and 125
for "cannot test this commit" (skipped); any other exit code aborts the
bisect. Keep the script outside the repository so checkouts do not change
it, and if it patches the tree to build, restore the tree before exiting.
Use `--first-parent` to land on the merge that brought the bug in, and the
`old`/`new` terms when you are hunting a change that is not a regression.
`git bisect reset` returns you to where you started. For a performance
regression, measure a baseline first and bisect on the measurement.

## 3. Find the root cause

- Compare with something that works: similar code in the same codebase, or
  the reference you were following, read in full. List every difference,
  including ones that "cannot matter".
- When the error surfaces deep in a call chain, trace backward: what passed
  the bad value, and what passed it to that, until you reach where it was
  first produced. Fix there, not where it was noticed.
- In a system of several parts (client, socket, server process, database,
  external service), log what enters and leaves each boundary once, to find
  which part breaks before studying any one part.

Write 3 to 5 ranked hypotheses before testing any; one hypothesis anchors you
on the first plausible idea. Each must be falsifiable: "If X is the cause,
then changing Y makes the bug disappear (or changing Z makes it worse)." A
hypothesis with no prediction is discarded or sharpened. If a human is
available, show them the ranked list: they may know one is already ruled out
or recently changed. Do not wait for an answer to keep working.

Test hypotheses one at a time, highest first, changing one variable per run:

- Prefer a debugger or REPL (on the BEAM, `iex` and `:sys.get_state/1`);
  otherwise log at the boundary that separates two hypotheses, each line
  tagged with a unique prefix (`[DEBUG-a4f2]`) so cleanup is one search.
- If the test refutes the hypothesis, revert the probe and take the next
  one; do not stack changes.

## 4. Fix behind a regression test

1. Turn the minimal repro into a test at a seam that reproduces the real
   bug pattern as it happens in use. If the only seam available is too
   shallow (it cannot recreate the chain that triggered the bug), do not
   write a test that would pass falsely: record that no correct seam exists.
   That is a finding about the design, and goes in the report.
2. Run the test and watch it fail for the reported reason. If you forced the
   red by editing code or a fixture, diff against a clean copy to prove the
   edit landed.
3. Make one change that addresses the root cause. No unrelated cleanups or
   refactors in the same change.
4. Watch the test pass, rerun the original un-minimised loop, then run the
   host's check command for the suites your change touches.
5. Add a guard at a second layer only when the same bad value can arrive by
   another path you can name.

If a fix does not work, revert it and go back to step 3 with what you
learned. After about three failed fixes, especially when each one exposes a
new problem somewhere else, stop fixing: the design itself may be wrong.
Report that and discuss it before trying again.

If the cause seems truly external or timing-dependent, distrust that first
(it is often an investigation stopped early); if it holds, record what you
ruled out, add handling (retry, timeout, clear error) and logging, and say so.

## 5. Clean up and report

Before calling it done:

- The original loop no longer reproduces the bug.
- The regression test passes, or the missing seam is written down.
- Every tagged debug log is gone (search for the prefix).
- Throwaway harnesses are deleted or moved somewhere clearly marked.

Report, in the commit or pull request and to whoever asked: the symptom, the
loop command, the root cause (the hypothesis that held and the evidence that
confirmed it), the fix, the regression test (or why there is none), and any
design problem the investigation exposed.

## Do not

- Propose or apply a fix before you have a red loop and a root cause.
- Bundle several speculative changes into one run.
- Assume a red test outside your diff belongs to someone else; check the
  trunk tip first.
- Replace a flaky wait with a longer sleep.
- Paste secrets, tokens or full auth headers into output, tests or reports.
- Leave debug logging, harnesses or servers you started running behind you.
