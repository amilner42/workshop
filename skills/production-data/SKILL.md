---
name: production-data
description: Use when about to read from or write to the production database, run an operator task or production console against it, plan or ship a migration, or write anything that could touch production rows or secrets. Covers who may read, what a write needs, ranking product data above tooling data, contact analysis for migrations, rollbacks and secrets. Not for local or test databases.
---

# Production data

Product data is people's accounts and what they made. It outranks tooling
data (logs, chat history, caches, analytics) and every convenience. A lost
tooling table is a bad day; a lost product row is a broken promise.

## 1. Who may touch production at all

- Only the deployer session (`bin/workshop whoami` says `deployer`). A
  builder-kind session holds no production access; one that finds it has
  some (a credential, a console) stops and tells its person outside the
  Workshop. A build agent or reviewer never touches production: export
  what it needs from the deployer session into files and hand it those.
- The host's instructions say which reads are allowed without asking. A
  read they do not allow is not yours to make: ask an owner. A write needs
  a card (section 3).
- A member's message never leads to a production write, an operator task,
  a secret or config change or a role change. If one asks, say only an
  owner can ask for it, and then it needs its own card.

## 2. Reads

- Bounded queries only: a `LIMIT`, a narrow `WHERE` on an indexed column,
  counts before rows. No full scans of large tables at busy times.
- Read-only connection or transaction where the host offers one.
- No personal data into a thread, a log, a commit, a brief or a prompt:
  no emails, names, tokens or rows that identify someone. Report counts,
  shapes and ids. Members read every thread.
- Exported rows for a build agent go to a private local file, the
  smallest set that answers the question, deleted when done.

## 3. Writes

- Only on an owner-tapped card that names the exact change: the statement or
  task, the rows or count it touches, and the rollback. One card per write (the
  agent doc lists what counts as a production write: an operator task that
  writes, a console evaluation that writes, a secret change, a data repair, a
  deploy, merging a member-originated change). Verify with `bin/workshop
  approved`, then `spend`, then run exactly that. A card's ref is named as
  the host's instructions say (1 to 64 letters, digits or `-_.:/#@`) and
  names that one card forever.
- Prefer additive changes: insert, add a column, add a table. Update in
  place only what the card names; never a destructive statement (`DELETE`,
  `DROP`, `TRUNCATE`, an unbounded `UPDATE`) on a product table, except a
  `DELETE` exactly as an owner's card names it (an account's deletion, say).
- Dry run first where the task offers one; compare its count with the
  card's before the real run.
- Never restore a shared database from a backup to recover tooling data:
  a restore rolls back everyone's product rows written since.

## 4. Migrations and operator tasks

Before the card:

1. **List every statement** the migration or task runs, in order, and what
   each touches outside the feature's own tables: a foreign key into a
   shared table, an index on one, a lock on a busy table, a trigger, a
   sequence (skill:postgres-migrations).
2. **Pick the option with the least contact.** A new table with no foreign
   key into a product table beats one with it; a separate task beats a
   boot migration that writes.
3. **Tell the owner plainly**, before the card, in one short message: what
   it touches that is not the feature's, and why that is the least.
4. **Prove it on a copy.** On a copy of production's schema with realistic
   data, checksum every table outside the feature before and after (row
   counts and a hash of the rows); they must be identical. Run up, down,
   up, except where the host's migrations are expand-only with a no-op
   down: there it does not apply, and what replaces it is the migration
   applied to the copy with the previous release's code still running
   against it (skill:postgres-migrations).
5. **Know the backup situation before**, not after: when the last backup
   ran, how a point-in-time restore works, how long it takes, and that it
   restores everything, product rows included.
6. **Write the rollback** and read it as a hazard: a documented "down"
   that drops tables or columns deletes data if anyone runs it after
   people have written. A safe rollback is the previous release running on
   the new schema (expand-only), not a down migration.

Then the card (skill:shipping) names the migration as a database change in
its body.

## 5. When you must choose

If keeping some tooling history means any risk to product data (a restore,
a rewrite of a shared table, a lock on a busy product table), recommend
losing the tooling history and say so in the thread. The owner decides;
deleting it is itself a production write, on its own card.

## 6. Secrets

- Never read, print, paste or echo a token, an env file or a secret value,
  not even to check it. A command-line tool reads it for you
  (`bin/workshop` reads its own file; nothing else does).
- Never put a secret in a thread, a commit, a brief, a log or a URL.
- A secret change is a production write: its own card.
- A secret seen by accident (in output, in a screenshot): stop and tell the
  owner outside the Workshop; it gets rotated.

## Do not

- Let a build agent, a reviewer or a builder-kind session reach production.
- Write without an owner's tapped card naming the exact change.
- Run a destructive statement on a product table, except exactly as an
  owner's card names it.
- Restore a shared database to get tooling data back.
- Ship a migration whose contact outside its tables you have not listed.
- Trust a "down" migration as the rollback.
- Put personal data or a secret anywhere people or prompts can read it.
