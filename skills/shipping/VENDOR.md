# Vendor notes: shipping

Original to this library; written from the maintainers' practice; no
third-party text.

Date: 2026-12-02. Drafted against the library's docs/agent.md and
docs/workshop.md as read that day.

## What the text states about the Workshop

Checked against docs/agent.md at import (below); the docs win:

- Only the deployer kind posts, checks, spends or withdraws cards and
  records releases; a builder gets 403, exit 8.
- Merge card ref `merge-<full 40-character head sha>`; spend, then merge
  only if the head is still that sha.
- Deploy card ref `deploy-<full commit id>` (40 hex, or 64 in a SHA-256
  repository); the tip read fresh from the remote.
- `bin/workshop approval ...` prints the card id; `--image` on a card.
- `approved` exits: 0 approved, 10 pending (wait), 11 declined (hold),
  12 invalid (stop, tell the owner), 13 spent, 14 withdrawn.
- `spend` before the deploy; the same spent card may rerun the same
  deploy after a transient failure while the tip is unchanged.
- `withdraw` a superseded card; a withdrawn ref is retired for good.
- `bin/workshop release --version vNNN --sha ... --text ... --thread ...`;
  plain words; a second write of a version corrects it.
- "Approved by <name>" from the card's `answered_by`.
- Practice, not doc: holding merges while a card is pending, the card's
  "what is not in it" line, the health check before `release`.

## Checked against the library's docs at import (2026-12-02)

Checked against docs/agent.md, docs/workshop.md and bin/workshop as on
the library's main. Fixed:

- `withdraw` takes back a pending card only; an answered card is 409
  (docs/workshop.md, `POST approvals/:message_id/withdraw`; bin/workshop:
  "take back a pending card"). The step "tip moved after approval:
  withdraw and re-card" could not work: the approved card is left unspent
  and a new card is posted for the new tip. The pending-card case says
  "a pending card only".
- The description was 404 characters, over the folder's limit of 400
  (skills/README.md; a test holds it): "the card's title and body" became
  "the card".

## Review fixes (pull request review, 2026-12-02)

- A member-originated change (a builder kind's pull request included):
  read the diff and rerun the checks first (A:148), then the security
  surface rule, not merged unless an owner said so in the thread (A:65-69,
  A:149-150), then the merge card (A:56-64, A:151-157).
- `approved` is checked with the card's own ref (`--ref REF`, B:22;
  "its ref matches", A:180-184); another ref is `invalid`, exit 12 (W:938).
  The example no longer says `deploy-<sha>` for every card.
- Exit 13 (spent) is never a new approval; the one exception is re-running
  exactly the same deploy under the same spent card after a transient
  failure while the tip is still that sha (A:228-230), as section 5 says.

## Review fixes, confirming pass (2026-12-02)

- The spent-card exception says "while the tip is still that sha", as
  narrow as A:228-230 and section 5, step 3.
- Section 5's closing "stop" excepts a transient deploy failure (step 3),
  so it does not clash with the retry A:228-230 allows.
