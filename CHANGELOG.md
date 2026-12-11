# Changelog

Newest first. A release names the library's version (`mix.exs`,
`Workshop.version/0`); the database's version is the migration version
(`Workshop.Migration.current_version/0`, docs/host.md, "The migration").

## 0.15.0

**Mock grids** (docs/workshop.md, "Mock grids"; docs/client.md).

- An agent sends mocks as a grid: the variants as columns, the pages as
  rows, each image labelled with both; a cell may be missing
  (`bin/workshop send --cell "Variant|Page=path"...` or `--grid
  grid.json`). Up to 24 images in a grid's message (ten otherwise), the
  same 6 MB each and 24 MB together.
- In the thread: a table of fixed-size thumbnails, both axes named, the
  pages' column held in view as it scrolls.
- In the viewer: left and right across the variants, up and down across
  the pages (keys, swipes and buttons), a header that says where you are
  ("Calm modern · Pip counter", "variant 2 of 3 · page 4 of 6") and a
  mini-map of the grid (tap to jump). Zoom and the rest unchanged.
- `mocks-first` sends mocks as a grid, variants named in words a person
  says back, pages named the same across variants.
- **Migration v17** (expand-only, the library's table only):
  `workshop_grids`.
## 0.14.2

**Searching the docs as a person would** (docs/workshop.md, "Searching
the docs"; docs/client.md, "Docs"). No migration, no dependency, no
service.

- **Words forgive their forms**: Postgres full-text search over the
  current version of each undeleted doc (questions, title, summary, tags,
  body): "approves a deploy" finds "Who can approve a deploy?"; stop
  words are ignored; quotes and minus as `websearch_to_tsquery` reads
  them. The text search configuration is a host setting
  (`config :workshop, search_language: "english"`, one of Postgres's
  built-in configurations; anything else raises).
- **Ranked as expected**: every word in one question, then the title,
  then the summary (or tags), then the body, then spread across the doc.
  When no doc holds every word, any word, and the answer says so
  (`matched: "all" | "any"`). The page's box matches its unfinished last
  word as a prefix (`prefix=1`).
- **What matched**: each row adds `matched_in`, `matched_questions:
  [{text, parts}]` and up to two `snippets: [{heading, text, parts}]` of
  about twenty words under their headings; `parts` puts the matched words
  at its odd places. Marks are private-use characters the database writes
  after taking them out of the doc's text: a doc cannot forge one, and
  nothing from a doc is ever HTML.
- **The questions alone**: `GET doc-questions?q=` (`{questions:
  [{question, parts, slug, title}], matched}`), and without `q` every
  question by doc, 50 docs a page; `bin/workshop questions [--q]
  [--offset N]`.
- **Headings outside fences**: a `#` line inside a fenced code block (a
  shell comment) is code, never a heading, for snippets and the section
  read alike.
- **A section alone**: `GET docs/:slug?section=Heading` (`{section:
  {slug, title, version, heading, level, text}}`); `bin/workshop doc get
  SLUG --section "Heading" [--raw]`.
- **Limits**: 60 searches a minute for each caller (people and both
  kinds of agent; 429 `search_limited`), the page's box asking once a
  500 ms pause in the typing; at most two searches at once a node
  (`Workshop.Docs.SearchSlots`; a third waits up to 500 ms, then 429
  `search_busy`); a view's or board's statements with `q` in one
  transaction, one slot and one time budget.
- **Cost**: one statement, two with the fallback, under a 2 s statement
  timeout (past it 429 `search_slow`, never a 500). Under `english` the
  stored `search` column serves title, summary and body. Measured on
  2,000 docs of about 6,900 characters: 70 to 90 ms a search, about 130
  ms with the fallback, 25 to 45 ms for the questions alone.
- **The skill**: `knowledge-base` searches the questions first, then the
  docs' snippets, then a section, and closes the loop: a question that
  took more than one search is added (as asked, and one rephrasing) to
  the doc that answered it; a stale doc is fixed while it is read. A
  doc changes only for what the agent verified itself; a member's claim
  that a doc is wrong is a request, and nothing about deploys, approvals,
  roles or secrets is weakened on a member's word.

**What changed on the wire**: `GET docs?q=` now answers its best 20 in
rank order in one page (`more` null; it was newest first, paged), with
`matched` and the new row fields; `answers` stays, now the results with a
matched question (each its best). Rows without `q` are unchanged. A
view's and a board's `q` now match as the search does (word forms,
questions and tags, the host's configuration; every word, in the view's
own order: no rank and no fallback). An older
client ignores the new fields; this client reads an older server's rows
(no matches) and shows its `answers` block as before.

**A host changes**: nothing required; `mix workshop.skills --write` for
the skill's new text; optionally `search_language`.

Left out: an index for the search (past about 5,000 docs, or searches
past 150 ms, a migration folding questions and tags into the stored
column and its index); a page of its own for the questions door; a
fence's own matching (any fence line, backticks or tildes, opens or
closes one).

## 0.14.1

- A half-answered form survives a full reload of its thread: the draft is
  asked for under the account the thread's page names (it was asked for
  under an empty account on a cold load, and refused).
- Enter or a digit on a focused button in a form (an option, a chip,
  Back) is that button's own press, never also a step; the own-words
  field keeps every key.
- docs/workshop.md: the bell keeps one entry a thread, so a form rings
  only as any agent message does.

## 0.14.0

**Questions in the chat** (docs/workshop.md, "Questions in the chat";
docs/client.md; docs/agent.md).

- An agent asks one to ten questions as one form (`bin/workshop ask
  --thread T --file form.json` or `--q "Header|Question?|A|B|C"
  [--multi]`): each a short header, the question, two to four options
  (the first maybe recommended) and always the person's own words.
- A person answers in place: one question at a time, the headers as a
  progress row, Back and Next, a review and Send (one question: its
  options and Send); nothing moves as they step or pick; a half-answered
  form survives a reload. Answered, it folds to a summary with who
  answered; the agent may withdraw an unanswered form.
- The answer reaches the agent's `wait` as a line of kind `form_answers`
  (the agent's own form reads as kind `form`) with the person's role and
  id: their authority, never an approval. Own words are one line; an `@`
  in them tags nobody.
- Forms ride ordinary agent messages (they ring, count unread and reach
  Telegram as any agent message); an old client shows their words.
- Agents alone ask (a builder in its own threads); no option may be a
  card's button; three open forms a thread, twenty an hour an agent.
- **Migration v16** (expand-only, the library's table only):
  `workshop_forms`.

## 0.13.0

**Docs in the chat** (docs/workshop.md, "Docs in the chat"; docs/client.md).

- **References**: `#doc:<slug>`, `#view:<slug>`, `#query:<name>` in a
  message's or a release's words are quiet chips with the current title
  on people's pages (`links` on the wire, resolved at read time; one that
  is gone stays words). The `#` picker offers docs, views and queries
  (`GET doc-links`).
- **Mentioned in**: a doc's page lists the threads and releases that
  reference it, newest first, at most ten, from an indexed table written
  with the message or release.
- **A doc's change in a thread**: an agent's doc write with `thread`
  (`--thread T`) is a quiet line in that thread, folded while nothing is
  written between ("3 changes"); never a message, a bell, Telegram, an
  unread or an agent's line; the same thread rule as `send`.
- **A chart in a message**: the docs' `chart` block draws in a message
  (three at most) in a box of fixed height, run by each viewer through
  the run door and its budget; previews show `[chart: <name>]`.
  `bin/workshop send --chart NAME [--chart-type] [--x] [--y]`.
- **Questions a doc answers**: up to 20 a doc, versioned with it;
  `POST docs/:slug/questions`, `bin/workshop doc question add|remove`,
  and the editor ("Answers", one a line). `docs?q=` matches them too and
  answers `answers` (the docs whose questions match, with the question)
  first.
- **The skill**: `knowledge-base` (search the docs first, answer with a
  reference, keep fresh answers in docs with their questions, data
  questions as a saved query and a chart); `the-loop` points at it.
- **Migration v15** (expand-only, the library's tables only):
  `workshop_docs.questions`, `workshop_doc_mentions`,
  `workshop_doc_events`.

**A host changes**: a v15 migration; `mix workshop.skills --write` for
the new skill.

Left out: a person's own doc edit recorded in a thread (agents only); a
chart's own height (one fixed box); questions ranked by full-text weight
(every word must appear).

## 0.12.2

From the first host's fitting.

- **Connection poolers in transaction mode** (docs/host.md, "Connection
  poolers"). Every statement of a run but the role check is now inside a
  transaction: the query runs under a savepoint, and
  `pg_advisory_unlock_all()` runs in the same transaction after it,
  whether it answered, failed or timed out (before, the unlock ran after
  the rollback, which a transaction pooler may send to another server
  connection, leaving a query's session advisory lock held). PREPARE and
  DEALLOCATE share one transaction too.
- **Queries off**: nothing offers Run or Run again; members and builders
  read "Queries are switched off for this app.", owners and the deployer
  the reason and the pointer to docs/host.md.
- A new view's name typed before the views or the tags arrive (a direct
  load of `/docs/views/new`) is kept.
- On narrow screens the board's List | Board has ids of its own,
  `#ws-board-layout-list` and `#ws-board-layout-board` (docs/client.md).

## 0.12.1

Two small fixes from review.

- The first-word check ends a `--` comment at a carriage return as well
  as a newline, as Postgres does, and a lone `\r` in saved SQL becomes a
  newline: `-- x\rDELETE ...` is refused before the database sees it.
- A board shows at most 50 tag columns (then `none`), saying "Showing
  the first 50 of N" past that (`tags_in_scope` on the wire), and counts
  its columns in one grouped query: a board is at most 52 queries, not
  two a tag.

## 0.12.0

**Saved views and boards** (docs/workshop.md, "Views"; docs/client.md,
"Views").

- A **view** is named: the tags a doc must carry, an optional "edited
  within" window, a tag scope to group by, newest or title, list or
  board. People and both kinds of agent make, change and delete them;
  not versioned (who last changed it and when); at most 50.
- The Docs list gains the views row (All docs, then each view), List |
  Board and Edit view; the address names the view and its layout
  (`<page_path>/docs?view=<slug>&layout=board`).
- A **board** groups by the view's scope: a column per tag in the tags'
  order, then `none`, with counts, each paging on its own; the whole
  width from 1024px, stacked sections on a phone. No drag and drop, and
  no "Move to" (left: moving a card is editing its tag, with a why).
- A tag has a **position** (0 to 999, or none), its place within its
  scope, set on its form (`tag edit --position N|none`): a board's
  columns and the tag lists go by scope, then position, then name, so a
  status board reads todo, doing, review, done.
- A query's page now has Delete (a quiet action asking why).
- **The wire**: `GET/POST doc-views`, `POST doc-views/:slug`, `/delete`;
  `GET docs?view=&column=&offset=`; `GET docs-board?view=`.
- **The CLI**: `views`, `view new|edit|delete`, `board VIEW`, `docs
  --view SLUG [--column TAG|none] [--offset N]`.
- **Migration v14** (expand-only): `workshop_doc_views`; one foreign key
  to `users(id)`; nothing in `users` changes; a nullable `position` on
  `workshop_doc_tags`.
- `views` is now a reserved doc slug.

**A host changes**: a v14 migration and two page routes
(`/docs/views/new`, `/docs/views/:slug/edit`).

From the author's earlier project: a tag's sort key (here a number), a view's shape (tags, group by, an
edited window, sort, layout) and the board's "none" column; left out:
buckets, personal and team scoping, sub-group-by, icons, versions.

## 0.11.0

**Saved queries and charts** (docs/workshop.md, "Queries and charts";
docs/client.md, "Queries and charts"; docs/host.md, "Queries and charts
(v13)").

- **Saved queries**: named SQL against the app's own database, inside
  Docs (Docs | Queries | Tags). Versioned as docs are: every save a
  version with a required why, who (and their role then) and when;
  history; restore; delete and undelete. Names are immutable
  (`^[a-z][a-z0-9-]{0,39}$`); SQL is 10,000 characters at most. Anyone
  with a role and both kinds of agent may write and run them, as the
  owners decided.
- **Whether queries run at all**: once a node the library asks the
  database what its role may do, and queries are off (a plain sentence
  on the Queries page, in each chart, 409 `queries_off` at the run door,
  `query run` exit 16; no override) for a superuser, REPLICATION, a
  member of `pg_read_server_files`, `pg_write_server_files`,
  `pg_execute_server_program`, `pg_signal_backend`, `pg_monitor`,
  `pg_read_all_data` or `pg_checkpoint`, or a role that may use dblink
  or a foreign server, checked for every role the session can become
  (a member of, inheriting or not; the session user after a `SET
  ROLE`), and kept until the node restarts. A role that may call
  `pg_logical_emit_message` runs, with a warning to the owners.
- **Running one**: on one connection, a read-only transaction with a
  statement timeout (5 s, lower by `query_timeout_ms`), a lock timeout
  and an idle timeout, always rolled back, then the connection's
  advisory locks released. One prepared statement, the SQL wrapped as a
  subquery under `LIMIT 1001`, so writes, DDL, `COPY` and second
  statements are syntax errors before they run; before it, the saved SQL
  must start as a query (SELECT, WITH, VALUES, TABLE or a parenthesis,
  checked before the database sees it), and is prepared on its own
  (never executed) in a short transaction of its own, so it cannot close
  the wrapper, whose names are fresh each run, and holds no lock past
  the prepare. The database turns each
  row into its JSON text and sends rows only while their running total
  is within 1 MB, so a run brings the app about 1 MB at most whatever the
  query builds. At most 1,000 rows (`truncated` past them or past the
  bytes), 2,000 characters a cell. At
  most 2 runs at once a node (`query_concurrency`), busy at once past it;
  a run that does not answer 2 s past its timeout is killed. Results
  kept 60 s a query version (errors 10 s), single flight; a caller's
  minute is 60 runs and 20 s of running time that really ran (cached
  answers are free); Run again is 10 a minute a caller. Errors are the database's own words, never a
  stack or the connection's.
- **Charts**: a fenced `chart` block naming a saved query: `draw:`
  table (default), line, bar or combo (one to four series, a right
  axis), `x:`, `y:`, `series:`, `title:`. Rows are asked when a chart
  comes into view, one request a query; the head says when it ran, with
  Run again. Tables are Elm's; lines, bars and combos are Apache ECharts
  5.6.0, shipped as `priv/static/echarts.esm.min.js` and imported only
  when one is on screen (its tooltip is canvas text: no value is HTML).
- **The wire**: `GET/POST queries`, `GET queries/:name`, `/history`,
  `/docs`, `POST queries/:name`, `/restore`, `/delete`, `/undelete`,
  `/run`, for people and both kinds of agent; the note on every agent
  answer carrying SQL or rows.
- **The CLI**: `queries`, `query get|new|put|history|restore|delete`,
  `query run NAME [--fresh]` (rows as JSON lines; a failed query prints
  the note and its error and exits 5; queries off exits 16).
- **Migration v13** (expand-only): `workshop_queries`; two foreign keys
  to `users(id)`; nothing in `users` changes.
- `queries` is now a reserved doc slug.

**A host changes**: a v13 migration; three page routes
(`/docs/queries/:name`, `/edit`, `/history`); one `Plug.Static` line
serving the library's `priv/static/echarts.esm.min.js` at
`/workshop-assets` (or `echartsUrl` to `installWorkshop`); optionally
`query_timeout_ms`, `query_concurrency` and `query_repo` (docs/host.md,
"Fencing queries": what the default exposes, and the fence, a login role
of the host's own with a connection limit, its own timeouts and
`pg_logical_emit_message` revoked; a `SET LOCAL ROLE` is not a fence, and
is not offered). A host whose app connects as a superuser has queries
off until it fences them.

From the author's earlier project: the ECharts build and its option
building (a time axis for dates, a combo with a right axis, area under a
single line), with its fault fixed: values never reach tooltip HTML.

## 0.10.0

**Docs replace the knowledge base.** The app's own notes, written by
people and agents alike (docs/workshop.md, "Docs"; docs/client.md,
"Docs"): a list with a search and tag filters, a doc read like a README,
every save a version that says why, any version open read only with
Restore, a history whose main line is each version's why, a plain
textarea editor beside its preview (side by side from 1024px, Write |
Preview tabs under it), tags with a description, a colour and scopes
(`scope:value`, one a doc), and one orientation doc a database
constraint keeps from being deleted, pinned first, "Agents read this
first". Step 1: saved views, a board and charts come later (a `chart`
fence is a plain code block until then).

**Migration v12** (expand-only): two new tables, `workshop_docs` and
`workshop_doc_tags`; three foreign keys to `users(id)` (SHARE ROW
EXCLUSIVE on `users`, no scan, to the commit); no column, row or index
of `users` changes (docs/host.md, "Docs (v12)").

**The wire.** People and both kinds of agent, the same doors:
`GET/POST docs`, `GET/POST docs/:slug` (a save names `base`; 409
`changed` with `current`), `POST docs/:slug/edit` (exact-text replaces,
each matching once), `/restore`, `/delete`, `/undelete`, `GET/POST
doc-tags`, `POST doc-tags/:slug`, `/delete`; agents also `GET
orientation`. A why is required of everyone. A day's doc versions,
counted in the database inside the write: 500 for a person, 300 for the
deployer, 100 for each builder (429 `docs_budget`). Tag writes are 20 a
minute for each writer, and an app has at most 300 tags. One-line fields
refuse control characters, line separators and bidirectional marks (and
so do the database's checks). Each version's `by` says the writer's
`role_at_write`. An old correction thread is renamed and moved like any
other, and an agent reads an old `truth` or `dispute` line as a fixed
line with none of its words. A
write is said on the lobby (`{kind: "doc", slug, version, deleted}`);
nothing rings the bell or goes to Telegram. Every agent answer with a
doc's words carries `note`.

**The CLI.** `orientation` (the session's first read after `whoami`),
`docs`, `doc get|new|put|edit|history|restore|delete`, `tags`, `tag
add|edit|delete`; exit 19 when a doc changed since `--base`. Its terminal
cleaning now also drops U+2028 and U+2029.

**Removed, every piece of the knowledge base:** the Knowledge section and
its pages (`Workshop.Knowledge`, `Workshop.Truth`), the "always read"
strip, cited rows, "Wrong?" and correction headers; the doors under
`truths` and `brief` for people and agents; the bell's entries and
Telegram's lines about facts; `bin/workshop brief`, `fact`, `facts`,
`truth`, `truths` and `send --cite` (exit codes 16, 17 and 18 retired);
the agent's note, `whoami`'s `truths`, the people's list's `truths`,
a message's `truth` and `cites` and a thread's `truth_id` on the wire;
the `truths:` config key. **Kept:** v10's tables, unread and unwritten
(a later release drops them); a message of kind `truth` or `dispute`,
drawn as a quiet line by its stored words; `<page_path>/knowledge...`,
which the page now sends on to `<page_path>/docs`.

**A host changes:** the page routes (add the docs' addresses; keep the
knowledge ones for old links), a migration for v12, `config :workshop,
truths:` removed, and its `AGENTS.md`'s `bin/workshop brief` becomes
`bin/workshop orientation` (docs/host.md, "Docs (v12)"). Two new ports,
`workshopGuard` and `workshopReplace`, are the library's (a host must
not declare them). No new overlay, no new token.

**Choices, the smaller one each time:** links in a doc are drawn as
their words, not as links; the orientation is seeded when docs are first
read, not by the migration; Restore's why is written for the person
("Restored v5."); a draft lives while the page is up (leaving the
Workshop for a host page drops it; closing the tab warns); a tag picked
on the Tags page is not an address of its own.

Parts derive from the author's earlier project: the versioned rows (a
doc's first version's id as its key, the superseded mark, supersede then
insert), the orientation flag with its unique index and its check, and
scoped tags with a description, without its faults (a tag rename there
rewrote past versions; here it changes current versions only).

## 0.9.1

Fixes the first host found on the real page. No migration, no wire
change, no new route, port, overlay or token.

**A host note** (nothing to change for a host whose router already does
this): some Workshop places differ only by their query (from 0.8.0,
`<page_path>/releases?v=<version>`). The host's own client router must
treat a changed query as a navigation and hand the new URL to the
Workshop page, comparing the whole route (`Workshop.Route.fromUrl`), not
only the path. The symptom otherwise: a release row changes the address
but opens nothing on a narrow screen (docs/host.md, "The router";
docs/client.md, "Routes").

- **"N new or changed · Show" is one line** at 320 (it wrapped to two):
  its room is 12.8em on the note's line, enough for the capped "99+ new
  or changed · Show"; the rows still never move.
- **The section bar keeps an edge** at every width (10px under 420px; it
  was 4px), and the four sections and the gear still fit at 320.
- **Exactly one section looks selected.** A section's hover no longer
  fills it (only its ink changes, and only where a pointer hovers:
  `@media (hover: hover)`), so the last tab clicked or tapped never
  looks selected beside the real one; focus is the ring only.
- **A skill has one title**, the head's: the document no longer repeats
  the name as its first heading (`.ws-doc-title` is gone from a skill's
  page); what the skill is for is a quiet lead line (`.ws-doc-lead`) under
  it.
- **A detail's head and body share one left edge** from 1024px (a fact,
  a release, a skill): the body no longer sits a few pixels in from the
  head's title.
- **The version leaves the bar under 360px by a class**, `has-four` on
  `.ws-sections` while all four sections show, set by the page, so it
  holds where `:has()` is missing.

## 0.9.0

Skills is a section of its own, and "truths" are called **facts**
wherever a person or an agent reads them. No migration, no wire change,
no new route, port, overlay, token or Config field.

What a host must do: nothing required. A host whose smokes look for the
words or the switch reads below; its agents may switch to `bin/workshop
fact ...` and `facts` when they like (the old names still work).

**Skills, its own section**

- The section bar is Inbox, Releases, Knowledge (while facts are on) and
  Skills (while the server shows skills), each a list and an item.
  `#ws-tab-skills` now exists in every state where skills exist (before,
  only while facts were off).
- The Truths | Skills switch is gone: `#ws-reads-switch`,
  `#ws-reads-truths`, `#ws-reads-skills`, `.ws-reads-switch` and
  `.ws-reads-link` no longer exist. The Knowledge column's head and the
  Skills column's head each say what their list is
  (`.ws-col-head.ws-reads-head`).
- The bar fits at 320 with four sections and the gear: under 420px the
  pills tighten, and under 360px with all four sections the version
  (`#ws-ver`) is hidden (the Releases column's head says what is live).

**Facts, not truths, for people and agents**

- Every word a person reads: the page (labels, placeholders, empty states,
  "Fact #41", "Used 3 facts", "The agent reads 12 facts first", "Kept: the
  fact stands"), the quiet lines in threads ("says a fact used here is
  wrong", "kept it: the fact stands", the withheld placeholder), the bell
  and so Telegram ("says a fact is wrong", "A fact was corrected", "A
  pinned fact was replaced", "Fact #41", the sub "Facts"), and every error
  sentence ("Facts are not turned on for this app yet.", "Facts hold no
  secrets, emails, tokens or card refs.", "That fact changed. Read it
  again.", the budgets and the rest).
- Every word an agent reads as prose: the `note` ("Facts are notes written
  by agents and people of this app. ..."), error sentences, `bin/workshop`'s
  usage and messages, and the docs. The CLI's commands are `bin/workshop
  fact add|search|get|link|unlink|tag|retire|dispute|dismiss` and
  `bin/workshop facts`; `truth ...` and `truths` still work, with the same
  behaviour and exit codes.
- Kept as internal names (docs/workshop.md, "Facts", Names): the routes
  (`/truths...`), the JSON keys (`truth`, `truths`, `truth_id`, `cites`),
  the message kinds `truth` and `dispute`, the error codes (`truths_off`,
  `truth_content`, `not_your_truth`, `truth_budget`), the bell's
  `truth-<id>` subjects, the config key `truths: true`, the reserved
  `wrong-<n>` title, the ids and classes (`#ws-truth-page`, `ws-truth-*`,
  `is-truth`), the Elixir and Elm modules and the tables.
- A test holds it: no string the page draws and no sentence the server
  answers says "truth", but for those names.

## 0.8.0

The page's hierarchy: one layout rule everywhere, and emphasis where the
eye should go first (skill:visual-hierarchy). No migration (the database
stays at version 11), no new route, port, overlay, token or Config field.

What a host must do: nothing required. A host whose smokes or styles
reach into the page reads what moved below.

- **A section bar** (`nav.ws-sections`) now spans the page under the
  host's bar: Inbox, Releases and the third tab as pills, the current one
  filled, the gear (`#ws-agent-open`) at its end. The tabs keep their ids
  (`#ws-tab-inbox`, `#ws-tab-releases`, `#ws-tab-knowledge`,
  `#ws-tab-skills`) but are no longer inside the list column
  (`.ws-list-head` is gone). The live version (`#ws-ver`) is back beside
  Releases in every state, as quiet text. On "My agent" no tab is
  selected.
- **Every section is a list and an item.** From 1024px the left column is
  the list of the section you are in and the right side the item picked;
  under 1024px one at a time (the list, then the item with a back arrow;
  `.ws.is-open` whenever an item is shown, "My agent" included). The
  `is-releases` class is gone, and so is the empty `.ws-list-rest`.
- **Inbox**: New thread (`#ws-new`) is now a labelled, filled button in
  the list column's head beside "Show archived" (it was the `+` icon in
  the tab row); the empty side says what threads are for and offers New
  thread again, quieter (`#ws-new-empty`).
- **Releases**: the versions are rows in the list column
  (`ws-rel-row-<version>` links; `li.ws-rel-entry` with `data-version`
  and `is-live` kept; `#ws-releases` and `#ws-rel-live` there), and the
  release picked is shown in full on the right (`#ws-rel-detail`), the
  newest by default. A release has an address,
  `<page_path>/releases?v=<version>`, the same page address with a query,
  so a host serves nothing new; a deploy card's "Live in vNNN" links to it.
  No more stack of bordered cards.
- **Knowledge**: the Truths | Skills switch (`#ws-reads-switch`) heads the
  list column; the truths or the skills are the list, the truth
  (`#ws-truth-page`) or skill (`#ws-sk-page`) picked is the right side,
  its row selected (`is-selected`), else a sentence saying what truths or
  skills are (`#ws-kn-pick`, `#ws-sk-pick`). The addresses are unchanged
  and now mean "that item selected".
- **Emphasis and boxes**: one filled button a screen; a list's repeated
  Confirm is a text button; secondary actions outlined. A truth's page,
  a release and a skill sit on the surface without a card. A skill reads
  like a README: body text at 16px on a capped measure, headings in clear
  steps with hairlines, real bullets and numbers, inline code tinted,
  fenced code the one boxed element, tables as ruled rows of text, "Sources
  and licences" a plain disclosure. A document's `#` heading is now an
  `h2` (the page's title is the `h1`).
- **The client**: `Workshop.Knowledge.view` is now `columnView` and
  `detailView`; `Workshop.SkillsPane.view` likewise;
  `Workshop.Releases.view` is `columnView` and `detailView` (its
  `ViewConfig` gains `picked`, `onPick`, `onBack`, `href` and `listHref`);
  `Workshop.Route` gains `Release String`. A host that embeds only
  `Workshop.Page` changes nothing.

## 0.7.1

A skill on visual hierarchy. No migration (the database stays at version
11), no new route, port, overlay or Config field. What a host must do:
`mix workshop.skills --write` and commit the new folder and the lock.

- **`visual-hierarchy`** (skills/visual-hierarchy/): load it before
  designing or changing any screen, panel, list, form, empty state or
  navigation. Decide the screen's one purpose and one primary action
  first, rank what the eye hits, one filled button per view (destructive
  never primary, verb labels), whitespace before boxes (a box only for a
  stated reason, never a box in a box, lists as rows, long text on the
  surface at a capped measure, chips only for real tags and states),
  "where am I" and the selection unmistakable, empty states that offer the
  action, and the glance tests (one second, squint, greyscale, count the
  loud things and the boxes) run on the agent's own stills. Written here
  from design-system guidance and agent skills read in full; one sentence
  quoted under the Open Government Licence v3.0 (its `VENDOR.md` and
  `LICENSE-upstream.txt`).
- `frontend-components` and `mocks-first` point to it.

## 0.7.0

The library's skills, readable in the Workshop: read only, so nobody has
to open the code to see them. No migration (the database stays at version
11), no new Config field, port or overlay.

What a host must do: serve its app shell at two more page addresses,
`<page_path>/skills` and `<page_path>/skills/:name`, like the other
Workshop routes (docs/host.md, "The router"). Nothing else; what agents
load is unchanged (the host's copies, `mix workshop.skills`).

- **Compiled in.** The skills under `skills/<name>/` are read when the
  library compiles (each file an `@external_resource`), so a deployed
  host serves them with no file access: each is its name as agents load
  it (`workshop-<name>`), its `description`, its `SKILL.md` body, its
  reference files and its sources and licences (`VENDOR.md`, any
  `LICENSE-upstream.txt`).
- **Two doors for people**, read only, a role-holder's only, each one of
  the reader's minute of acts: `GET <path>/skills` (`{version, skills:
  [{name, description}]}`) and `GET <path>/skills/:name` (`{version,
  skill: {name, description, body, references, sources}}`; an unknown
  name 404). Anybody else gets the unknown answer; agents, of either kind,
  have no door here. The people's list gains `skills` (how many), additively.
- **The third tab is what agents read.** While truths are on it is
  "Knowledge" and its pane starts with a switch, Truths | Skills (its row
  reserved, so nothing moves; on a short landscape screen in the pane's
  head row); while truths are off it is "Skills". With a third tab the
  live version is on the Releases pane only, as since 0.6.2. The head
  still fits at 320, 390 and in the 340px column.
- **The list**: a row each, the name and the description clamped to two
  lines (one height), and a search on the page. **A skill's page**: its
  name, description, a line naming the library's version and saying the
  app's own copy is what agents load and its own instructions win, the
  text, the reference files, and "Sources and licences" folded.
- **A small Markdown reading** (`Workshop.Markdown`), no dependency:
  headings, paragraphs, lists, quotes, fenced and inline code, bold,
  tables as preformatted text, all drawn as text; raw HTML stays words and
  a link is shown as words, never an anchor.

## 0.6.2

The Knowledge interface's layout, found by the first host to turn truths
on, and the open points of its last review. No migration (the database
stays at version 11). What a host must do: nothing (no new route, port,
overlay, token or Config field).

- **The list head fits.** With the Knowledge tab the head overflowed:
  the plus past the screen at 320 (and the Inbox's left padding gone),
  and past the 340px column at 1024px and wider, under the Releases pane's
  head, where a click on it was taken. Now, with three tabs, the live
  version is not in the Releases tab (it is on the Releases pane); with
  two tabs (truths off) the tab carries it as before. The tabs, the gear
  and the plus fit on one line at 320, 390 and in the column, the Inbox
  keeps its padding at 320, and selecting a tab moves nothing.
- **"N new or changed · Show" moves nothing when it appears** (it moved
  the first row about 4px at 320): its room is kept, a fixed width on the
  note's line, or under 600px wide a line of its own.
- **With truths off, a first load at `<page>/knowledge`** (or a truth's
  address) no longer starts the Knowledge pane or asks for truths before
  the list's answer says off: nothing starts until it says on.
- **On a short landscape screen** (600px wide or more, 500px tall or
  less) the search and the tags share a line, so the first truth is in
  view without a scroll.
- **The count of "N new or changed"** is of distinct truths, and only
  those in a state the open list can show.
- **A live change to a listed truth reads that truth alone**: the
  people's `GET truths/:id` gains `?part=truth`, answering `{truth}` (with
  `may`) without the story (additive; any other `part` is 422).
- **What is drawn clean**: `Workshop.Truth.clean` also leaves out combining
  strike overlays (U+0334 to U+0338), tag characters (U+E0000 to
  U+E007F) and blank fillers (U+115F, U+1160, U+3164, U+FFA0, U+2800),
  and makes line and paragraph separators (U+2028, U+2029) spaces; a
  thread's title on a truth's page ("From", "Cited in") goes through it.
- **The bell's agent mark is bounded**, as the truth mark is since 0.6.1:
  `POST bell/read` with an `agent-<id>` subject moves the reader's mark
  only to the newest agent event that reader may see at or below it.
- **Docs**: what each truth door answers while truths are off (409
  `truths_off`, a 404 where the role is asked first or for `keep`, or
  empty), docs/host.md's "Truths (v10)" naming the 0.6.0 page addresses
  and `--warning-fg`, and a "Rolling deploys" section (truths ship off,
  the switch on in a later deploy); docs/agent.md records a release
  before saying "live", as skill:shipping does.
- **Skills**: briefing-a-builder (a build agent pushes its own branch and
  opens the pull request, never the trunk; smokes on its own port and
  fresh database, never the gate's lanes), mocks-first (the planning
  session never writes code, a mock included), the-loop (the planning
  session reruns the checks itself before merging), verify-before-done (a
  red outside your change is still yours: run it alone on the trunk's
  tip; "Not verified" is never for a red you saw), diagnosing-bugs (load
  only a machine that is yours), postgres-migrations and production-data
  (with expand-only migrations and a no-op down, "up, down, up" is
  replaced by the previous release running against the migrated copy).
  A host sees them in its next `mix workshop.skills --write`.

## 0.6.1

Hardening of the knowledge base, before a host turns truths on. No
migration (the database stays at version 11), no new port, overlay or
Config field. What a host must do: nothing; a host that reads `brief`'s
`library` with a builder's token, or relies on a builder's unreviewed
truths in an agent's search, reads the changes below.

- **A dispute's reason may not tag anyone.** It becomes the correction
  thread's first message, the deployer's to read; a reason that tags a
  role-holder would have been stored as a plain message the agent reads,
  skipping the aside rule. Now `POST <path>/truths/:id/dispute` refuses
  it, 422 `validation_failed`, "A reason may not tag anyone with @: the
  agent would never read it. Dispute it, then write to them in its
  thread.", nothing written (the store checks it too). Refused rather
  than made an aside, so the agent always learns that a truth was
  disputed and why; the person tags whom they like in the thread after.
  No other truth door posts a person's words as a message.
- **A builder's unreviewed truths leave the agents' search and list.**
  `GET agent/truths/search` and `GET agent/truths` leave out a builder's
  truth no owner has reviewed, except for the builder that wrote it,
  unless the caller asks with `unreviewed=1` (`bin/workshop truth search
  ... --unreviewed`, `bin/workshop truths --unreviewed`; any other value
  but `0` or `false` is 422). Each truth in those two answers gains a last
  key, `unreviewed` (true: a builder's, no owner has reviewed it).
  `brief`'s `unreviewed` section and `GET agent/truths/:id` are
  unchanged.
- **`brief` tells only the deployer the library's version.** `library`
  (`version`, `migration`) is in the deployer's `brief` only, truths on
  or off; a builder's `brief` has no `library` key.
- **The bell's truth mark is bounded.** `POST <path>/bell/read` with a
  `truth-<id>` subject writes nothing while truths are off, and moves the
  reader's mark only to the newest truth event that reader may see at or
  below that id: an id from the future no longer marks later events read.
- **The content check reads a card's ref in any case and with a space**:
  `Deploy-<SHA>`, `merge <sha>` are refused as `deploy-<sha>` was.
- **`bin/workshop release` lowercases an uppercase sha**, as the server
  does (it used to refuse one with a usage error); the docs' usage names
  both lengths.
- **The hex package ships `bin/workshop` alone of `bin/`**: `bin/check`
  and `bin/check-client` are the repository's own checks.
- A test holds that a 64-hex release never marks live a card whose ref
  is its 40-hex prefix.

## 0.6.0

Truths for people: the people's interface for the knowledge base 0.4.0
put on the server. No migration (the database stays at version 11).

What a host must do: serve its app shell at two more page addresses,
`<page_path>/knowledge` and `<page_path>/knowledge/:id`, like the other
Workshop routes (docs/host.md); a host with tokens of its own may add
`--warning-fg` (docs/client.md, "The tokens"; without it the secondary
ink). Nothing else: no new port, no overlay, no Config field.

- **A truth born in a thread** is a line with a small mark: the line (a
  link to its page), who wrote it, its tags, its age, and unconfirmed,
  confirmed or unreviewed (a builder's, until an owner confirms it);
  "Wrong?" for a role-holder. Disputed, replaced or retired, it is struck
  and says so, with links to the correction thread or the successor.
- **Cited truths** under an agent's message: "Used 3 truths · 1 being
  corrected", opening to a line each.
- **The "always read" strip** over a new thread: "The agent reads N
  truths first", opening to the pinned lines (an owner unpins there).
- **The Knowledge tab** beside Releases: search, tags, Live, Verify these,
  Unreviewed, Disputed (and flagged), Ended, with Confirm where the reader
  may. **A truth's page**: its words, provenance, actions by role
  (Confirm, Wrong?, Pin or Unpin, Retire), flags with their reasons and
  Dismiss, disputes, history, pointers, often used alongside, cited in.
- **A correction thread**: its header (the truth struck, withheld from
  agents, who disputed it, provenance, pointers; Keep it for an owner,
  Withdraw for the disputer; the resolution's stamp), the composer
  inviting the reason, and a "Correction" mark on its row in the list.
- **"Wrong?"** asks for a short reason inline and opens the correction
  thread; the server's refusals (ten a day, seven days after a keep) are
  shown as its own sentence.
- **Live**: the lobby's truth line restates lines and citations at once;
  **the bell** marks a truth's entry by what happened.
- **The people's wire** gains, additively: `truths` (`"on"` or `"off"`)
  on every list answer; `truth_id` on every thread of people's list, a
  thread read and a dispute's answer (the thread's own column: which
  truth it corrects, null otherwise); `correction_thread_id` and `may`
  (what this reader may do, from the rules the doors enforce) on a
  person's truth; `state=unreviewed` and `state=flagged` on `GET truths`;
  `confirmed`, `reviewed` and `confirmed_at_ms` on a cited truth; `event`
  on a truth's bell entry (docs/workshop.md, "The wire: people", "The
  bell"). The agent's wire is unchanged.
- **`wrong-<number>` is kept for correction threads**: refused as a
  rename (422) and never taken as a new thread's title, by an agent or a
  person (docs/workshop.md, "Thread names").
- **The client draws what the server says**: actions from `may`,
  correction threads from `truth_id`, never a title or a name; Confirm on
  Verify these re-confirms what still holds; a builder's truth always
  carries its author and "unreviewed"; live changes patch rows in place
  ("N new or changed · Show" for the rest); reason boxes close on Escape
  and give the focus back; a broken truth on a message reads as absent;
  bidirectional and invisible characters are not drawn in a truth's
  words. The gallery and `bin/gallery` stay out of the hex package.
- **A dev-only gallery** (`elm/gallery`, `bin/gallery`) draws every
  surface from fixtures in light and dark; `bin/check-client` compiles it.

## 0.5.0

SHA-256 commits: a host whose git uses SHA-256 object ids (64-hex
commits) can card, approve, ship and record its deploys, as the docs
already promised. **Migration version 11.** A minor version because it
carries a migration, as every migration so far has.

What a host must do: one migration calling
`Workshop.Migration.up(version: 11)` (`def down, do: :ok`; docs/host.md,
"SHA-256 commits (v11)"), and record no 64-hex release until the deploy
carrying 0.5.0 is on every machine. A host on 40-hex commits sees no other
change.

- **v11**: `workshop_releases_sha` relaxed from 40 lowercase hex to 40 or
  64 (validated as it is added; ACCESS EXCLUSIVE on `workshop_releases`
  alone; `users` never named). `down(version: 11)` refuses over a 64-hex
  release unless `drop_data: true`, which deletes those releases.
- **A card's ref** (`Workshop.Rules.check_ref/1`): the general rule (1 to
  64 letters, digits or `-_.:/#@`) as before, and also exactly `deploy-`
  or `merge-` and a full 40- or 64-lowercase-hex commit: the only refs over
  64 characters, at most 71. Anything else stays a 422.
- **A release's sha** (`Workshop.Releases.check_sha/1`, `POST releases`,
  `bin/workshop release --sha`) and the running build's commit
  (`WORKSHOP_BUILD_SHA`) take 40 or 64 hex; a 64-hex deploy card reads
  "Live in" once its release is recorded.

## 0.4.0

Truths: a knowledge base of short facts and decisions about the host app,
written by agents in threads, cited in threads and corrected in threads,
designed against a hostile member or a stolen builder token trying to
steer or starve the deploying agent. **Migration version 10.**

What a host must do: one migration calling
`Workshop.Migration.up(version: 10)` (`def down, do: :ok`; docs/host.md,
"Truths (v10)"); then, in a later deploy once that one is on every
machine, `config :workshop, truths: true` (default false: every truth
write is refused and every read empty until then). No new route, page,
overlay or CSS.

- **v10**: `workshop_truths` (one line, a "use when" line, an optional
  body; never edited in place: a correction replaces it; who wrote it, who
  asked, who confirmed it and in which role, who reviewed it as an owner,
  who ended it; a full-text `search` column), its tags, pointers (with
  their author), citations, disputes and flags, and bell events;
  `workshop_messages.truth_id` and `workshop_threads.truth_id`; `truth`
  among an agent's message kinds and `dispute` among both. Expand-only;
  `down(version: 10)` refuses over data unless `drop_data: true`.
- **The agent's doors**: `GET brief`, `GET truths/search`, `GET truths`,
  `GET truths/:id`, `POST truths` (`replaces`, `links`, `asked`),
  `POST truths/:id/links|unlink|tags|retire|dispute`, the deployer's
  `POST truths/:id/dismiss`; `cites` on `POST messages`; `cites` on a card
  refused; `whoami` names `truths: "on"|"off"`.
- **A builder never withholds**: its dispute is a flag (five a day) that a
  person or the deployer turns into a dispute or dismisses. It writes
  truths only in its own threads (twenty a day, two hundred live) and
  changes only truths it wrote, never a pinned one.
- **People's doors**: `GET truths`, `GET truths/pinned`, `GET truths/:id`,
  `POST truths/:id/confirm|dispute|dismiss|keep|pin|unpin|retire`. An
  owner's confirmation is a review; a member's is recorded as a member's.
- **Withheld at read time.** A disputed, replaced or retired truth reaches
  no agent read path; one SQL fragment and one rule serve every path, and
  a test walks every agent route for any three-word run of its words.
- **Attribution and size.** Every truth an agent receives says who wrote
  it and who last confirmed it; `brief`'s index is capped at 300 (each
  truth once, most cited first, per-tag counts, `more`), and builders'
  unreviewed truths are listed apart.
- **Correction threads** belong to nobody, are titled `wrong-<id>` and are
  never moved.
- **The content check** refuses known token and key shapes anywhere,
  card refs, PEM headers, URLs with passwords, a secret-looking value after
  a secret's key (`token=<40 hex>`, never "Reset password: tap the link"),
  and personal email addresses (not `icon@2x.png`, not role addresses),
  after folding full-width and invisible characters.
- **Builders' words stay theirs**: agents never receive a flag's reason
  (only how many and whose), another builder's pointer note, or who asked;
  flags are 300 characters and 5 open at a time; a builder never changes a
  truth an owner reviewed. `brief`'s index is ordered by owner review, then
  the distinct threads the deployer cited it in, never raw citations.
- **Disputes close their loops**: a disputer's own keep is a withdrawal
  (no confirmation; it counts in their ten a day); a member whose dispute
  an owner kept waits seven days to dispute that truth again; dispute
  lines go only to the deployer's and the author agent's threads, once a
  truth a day; correction threads keep their computed name.
- **Attribution survives**: a truth, pointer, flag and bell event store
  their author's kind and a builder's person.
- **The bell**: "<name> says a truth is wrong", "<name>'s agent flagged a
  truth", "A truth was corrected", "A pinned truth was replaced", through
  `Workshop.Bell.rang/1`, so Telegram forwards them; what leaves names the
  truth by its id and the thread, never its words.
- **`bin/workshop`**: `brief`, `truth add|search|get|link|unlink|tag|retire|dispute|dismiss`,
  `truths`, `send --cite`, `truth add --asked`; exits 16 (withheld), 17
  (content check) and 18 (truths not on).
- **The page** draws `truth` and `dispute` lines as quiet lines; the
  knowledge page is a later release.

## 0.3.3

Six process skills. No migration (the migration version stays 9).

What a host must do: `mix workshop.skills --write` and commit the six new
folders and the lock; the one-line test then holds them.

- **Process skills** (`skills/README.md` says how they differ from the
  stack skills): `the-loop` (every session starts here), `briefing-a-builder`,
  `independent-review`, `mocks-first`, `shipping` and `production-data`.
  Written for this library from practice, no third-party text; each
  statement about the Workshop's commands, exit codes, roles and cards was
  checked against docs/agent.md, docs/workshop.md and `bin/workshop`, and
  where they disagreed the skill was corrected (each in its `VENDOR.md`).
- docs/agent.md, "Skills": load `workshop-the-loop` at the start of every
  session.

## 0.3.2

Follow-ups to the skills. No migration (the migration version stays 9).

What a host must do: `mix workshop.skills --write` and commit the result
(one skill's text changed).

- **A file the disk refuses while writing** (a folder not writable, a
  read-only file system, a temporary name already taken) is one line,
  `Workshop.Skills.Error`, like every other refusal; a temporary name
  someone else holds is left as it is.
- **Strays**: a temporary file a killed run left in a `workshop-*` folder
  the lock or the library names (`.<name>.workshop-tmp-<n>`) is listed by
  the dry run as `stray`, fails `--check`, and is removed by `--write`.
  Such names are safe to delete. A host's own folders are never looked in.
  A write that fails after making its temporary file (a full disk) removes
  it first; an unreadable folder or file is one line too.
- **`postgres-migrations`**: the NOT NULL recipe's precondition made exact
  (a default covers only writes that omit the column; also confirm no
  running release writes NULL explicitly), and the non-transactional
  recipe belongs in `up/0` and `down/0`, never `change/0`.

## 0.3.1

Skills, and the command that copies them into a host. No migration
(the migration version stays 9).

What a host must do: `mix workshop.skills --write`, commit
`.claude/skills/workshop-*` and `.claude/skills/.workshop-skills.lock`,
add the one-line test and the `AGENTS.md` line (docs/host.md, "Skills").
Then `--write` again on every upgrade.

- **Skills** (`skills/`, skills/README.md): eight checked skills,
  `accessibility`, `diagnosing-bugs`, `elm-client`, `frontend-components`,
  `postgres-migrations`, `postgres-queries`, `security-review` and
  `verify-before-done`, each with a `VENDOR.md` (sources pinned, licences,
  what was verified and how) and its upstream notices. Markdown only.
- **`mix workshop.skills`**: a dry run unless `--write`; copies each skill
  to `.claude/skills/workshop-<name>/` with a managed line and a lock of
  sha256 hashes; removes a skill the library dropped; refuses a host edit
  unless `--force`; `--check` exits 1 with the list; `--dir`.
- **`Workshop.Skills.check!/1`** for the host's test. The package now
  ships `skills/`.
- **Safe by construction**: no symlink is followed (one refuses the run);
  each file is written under a temporary name and renamed, the lock last;
  a CRLF library file, a dotfile in a skill or a lock this tool did not
  write is refused in one line. A host adds
  `.claude/skills/workshop-*/** -text` to its `.gitattributes`.

## 0.3.0

An owner's Telegram: each owner may have their bell sent to a Telegram
bot of their own as well (docs/workshop.md, "Telegram"; docs/host.md,
"Telegram (v9)"). Off until the host sets `public_origin` and
`encryption_secret`.

- **Migration v9** (expand-only): `workshop_telegram`, one row an owner,
  its key `REFERENCES users(id) ON DELETE CASCADE`. Its one statement
  naming `users` is that table's creation (SHARE ROW EXCLUSIVE, after any
  ACCESS EXCLUSIVE on `users`, no scan); `down(version: 9)` drops it and
  refuses while it holds a row. Adopt it with a migration calling
  `up(version: 9)` and `def down, do: :ok`.
- **The doors**: `GET telegram`, `POST telegram/token`, `telegram/code`,
  `telegram/check`, `telegram/settings`, `telegram/remove`: an owner's
  only (anyone else 404, a stranger the unknown answer), the host's
  forgery protection on the writes, a minute of thirty Telegram acts.
- **The token**: checked against a strict pattern before it reaches a
  path, sealed with AES-256-GCM under a key derived from the host's
  secret and bound to the account, never answered, broadcast, logged or
  inspected (`Workshop.Telegram.Secret`), blanked from the conn's params
  before the handler runs; a primary `:logger` filter redacts a bot token
  in any address that reaches a log at `:warning` or above.
- **Pairing**: an 8-character code (a keyed digest at rest, 15 minutes, once,
  compared in constant time), sent to the bot in a private chat; only that
  chat binds.
- **The fan-out**: `Workshop.Bell.rang/1`, the one function every
  bell-ringing write calls (a message through
  `Workshop.Handlers.People.announce_message/3`, a reaction, an agent
  event). Each owner whose Telegram is on gets one plain-text message per
  unread bell entry, made from that entry alone (`Workshop.Bell.entry/2`,
  `agent_entry/2`), the link from `public_origin`; the excerpt only when
  they turn it on; never a card's body.
- **Delivery**: `Workshop.Telegram.Outbox`, a bounded per-node queue
  (500, the oldest dropped and counted) sending from tasks, so nothing
  waits on Telegram; retries with backoff and Telegram's `retry_after`; a
  401 or 403 turns that owner's delivery off.
- **HTTP without a dependency**: `Workshop.Telegram.Httpc` on OTP's
  `:httpc` and `:ssl` (peer and host name verified against the system's
  trust store); a host's tests name a stand-in with `telegram_http:`. The
  library now starts `:inets` and `:ssl`.
- **Roles**: making an owner a member, or taking their role, through the
  operator tasks deletes their Telegram; every send asks the role again.
- **The client**: `Workshop.Telegram`, a card in "My agent" for an owner
  (docs/client.md, "Telegram").
- **Defanged words**: Telegram links URLs, `t.me/...`, `@names` and
  `/commands` even in plain text; every line but the final link is
  passed through `Workshop.Telegram.defang/1` (visible stand-ins for the
  characters those are made of).
- **Owner-only writes**: every write of a Telegram row is conditional on
  the owner role in the same statement.
- **Pairing codes** are stored as an HMAC under a key derived from the
  host's secret (not a bare sha256), drawn by rejection sampling.
- **Below v9**: 0.3.0 runs on a database at v8. Taking or changing a
  role checks for `workshop_telegram` before deleting from it; Telegram
  stays off until `public_origin` and `encryption_secret` are set, which
  a host should do only after `up(version: 9)` (docs/host.md, "Telegram
  (v9)"). Hosts should add `"token"` to Phoenix's `filter_parameters`.

## 0.2.0

Safer migrations for a host's database. No new migration version: a
database at v8 stays exactly as it is, and `up(version: 8)` over it only
reads the catalog.

- **`Workshop.Migration.adopt/1`.** A host whose Workshop tables were made
  by its own migrations, before this library, adopts them as version 1:
  the catalog is checked against v1's shape (tables, columns with their
  full types and modifiers, constraints, valid indexes,
  `users.workshop_role` and its check) and against anything outside the
  tables tied to them (another table's foreign key into them, a trigger,
  a rule, row level security: refused; views: allowed and named). When it
  matches, the version is recorded and nothing else is touched. When it
  does not, it raises `Workshop.Migration.ShapeError` with what differs,
  table by table, and changes nothing. `up/1` now refuses such tables
  until they are adopted. `stamp/1` stays, unchecked, for experts.
- **`down/1` keeps data.** It locks what it would drop (the Workshop's
  tables ACCESS EXCLUSIVE, `users` SHARE), then counts, and refuses
  (`Workshop.Migration.DataError`, naming each table and its row count,
  changing nothing) to drop a table holding rows or a column holding
  values, any account's `users.workshop_role` among them, unless passed
  `drop_data: true`. Every example in the docs is now `def down, do: :ok`.
  A `version:` outside 1 to the newest raises `ArgumentError` before
  anything, in `up/1` and `down/1`.
- **Least contact with `users`.** v1 reads the catalog before any
  statement on `users`: when the role column and its check are there it
  issues none; when they are missing it adds both in one statement. A
  call that goes on to v2 no longer makes the one-owner index only for v2
  to drop it. Every catalog check is scoped to its own table, so
  another schema's same-named constraint can never make one be skipped.
  Nothing writes a row outside the Workshop's tables; a test captures
  every statement, up and down, and holds the list and order of those
  naming `users` and the text of every `DO` block.
- **No lock upgrade on `users`.** Within one `up/1` call every statement
  that needs ACCESS EXCLUSIVE on `users` (v1's column and check, v2's
  index drop) runs before any that takes a weaker lock on it (the
  foreign keys, the index), so a migration never deadlocks with an app
  transaction that read `users` and then writes it. docs/host.md shows
  the two-migration pattern for a busy `users` table (`adopt` and
  `up(version: 2)`, then `up(version: 8)`), each holding one kind of lock.
- **`keep_one_owner_index: true`** on `up/1` passes over v2 without
  dropping v1's one-owner index: when adopting tables that already have
  the role column, no ACCESS EXCLUSIVE on `users` at all. From an empty
  database (no role column yet) v1's `ALTER TABLE users ADD COLUMN ...`
  still runs under ACCESS EXCLUSIVE, and the index is made.
  `Workshop.Migration.allow_several_owners/1` drops it later, alone and
  idempotently. While it is there a second owner's grant is refused with
  `{:error, :one_owner_index}` and a sentence, never a raw unique
  violation.
- **`lock_timeout:`** (default `"5s"`) on `up/1`, `adopt/1` and `down/1`,
  set with `SET LOCAL`: a lock that cannot be had fails the migration
  whole. A call outside the migration's transaction is refused.
- **`bin/workshop`**: an optional `WORKSHOP_DEFAULT_URL`, used only when
  neither the environment nor `workshop.env` names a URL; under
  `WORKSHOP_ENV_PREFIX` only the prefixed default counts; when used, one
  line on stderr names its origin.

### Changed

- **`bin/workshop` under `WORKSHOP_ENV_PREFIX` reads only the prefixed
  names.** With `WORKSHOP_ENV_PREFIX=MYAPP_`, `MYAPP_WORKSHOP_URL` and
  `MYAPP_WORKSHOP_TOKEN` are read from the environment and from
  `workshop.env`, and the plain `WORKSHOP_URL` and `WORKSHOP_TOKEN` are no
  longer a fallback in either place. A wrapper that set the prefix but
  relied on a plain name now stops with "no URL: set MYAPP_WORKSHOP_URL
  ..." (exit 2) or "no token: set MYAPP_WORKSHOP_TOKEN ..." (exit 3)
  instead of using it: write the prefixed names. This keeps one app's
  token from ever going to another app's address.
- **`workshop.env` is also read when the token comes from the environment
  but the URL does not** (before, a token in the environment meant the
  file was never read, and its URL ignored). Its mode-600 and ownership
  checks then apply too: a file that is not mode 600 now stops such a run
  with exit 3.
- **`up/1` refuses Workshop tables with no version recorded** (made before
  the library) until `adopt/1` has checked them; before, it ran v1 over
  them unchecked.
- `Workshop.version/0`; this changelog; docs: "Adopting tables you
  already have" and "What the migrations touch outside workshop_*" in
  docs/host.md, and the rows of v6 and v7 in docs/workshop.md.

## 0.1.0

The library as first released, with migration versions 1 to 8:

- **v8**: personal pins (`workshop_pins`).
- **v7**: my agent: online presence, a person's routing choice, members'
  requests for an agent, the agent events behind the owners' bells, whom
  a person's message was routed to, and moving a thread between agents.
- **v6**: reaction notes (`workshop_reads.reactions_seen_at`).
- **v5**: several agents: builders minted for one person, who own the
  threads that person starts, and handovers to the deployer.
- **v4**: thread names (`workshop_threads.named`: a person's name wins).
- **v3**: people to people: asides the agent never reads, tags and
  reactions.
- **v2**: any number of owners (v1's one-owner index dropped).
- **v1**: `users.workshop_role`, threads, messages, cards and their
  answers, images, read marks and releases.
