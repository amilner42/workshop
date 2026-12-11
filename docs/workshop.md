# The Workshop

A private chat inside the host app where the owners and invited members
talk with the development agent: a Claude Code session on an owner's
laptop (the deployer), and, for anyone an operator minted one for, their
own builder agent on their own machine ("Agents"). People write in
threads at the host's `/workshop`. The agents read and write through a
token-authenticated API, waking only when someone writes in a thread of
theirs (`bin/workshop wait`). An approval card in a thread is posted only
by the deployer and answered only by an owner (any of them, once), and
the app records that answer and who gave it.

How a host carries it: `docs/host.md`. Running the agent: `docs/agent.md`.
The page: `docs/client.md`.

## Who can see it

- `users.workshop_role` is `owner`, `member` or null. Only the operator
  task sets it, and no page can:

      mix workshop.grant <username> --role owner|member [--write]   # dry run without --write
      mix workshop.revoke <username> [--write]

  From a release, with `rpc` (below):

      bin/my_app rpc 'Workshop.Release.grant("alice", role: "owner", dry_run: false)'

- Any number of accounts may be owners, and each owner's tap approves a
  card: owners have equal authority. An app that wants a single owner
  simply grants one. (Before migration v2 a unique index allowed one at
  most; v2 drops it.)
- Revoking the last owner, or making them a member, is allowed (an
  operator may need exactly that), but the dry run and the write both say
  that no owner remains and that no card can be answered until one is
  granted.
- For everyone else the Workshop does not exist. That covers a guest, an
  account with no role, and **any session the host names no reader for**
  (`Workshop.Host`): a read-only view of another account, even one that
  holds a role:
  - the host's `/workshop`, `/workshop/t/:id`, `/workshop/releases` and
    `/workshop/agent`
    are its unknown page;
  - every API door answers exactly as an unknown address does
    (`Workshop.Web.Door` asks before forgery protection and before the
    body is read, so it is never a 403, and an upload is never read);
  - a join on `workshop:*` gets `unmatched topic`, the answer a topic with
    no channel gets;
  - `Workshop.me/1` and `Workshop.role/1` are nil, so the host's shell
    draws no Workshop row.
- The rule lives in one place: `Workshop.Rules.enter/1`. The host's page
  route, the door plug, every handler and the channel all ask it.

## The security model

- **Author from the session.** A message's author is the reader's account
  or, on the agent API, `agent`, and which agent the token is (a
  builder's id on the row, null for the deployer). Nothing in a request
  body can name an author. A message stores the role its author held when
  it was written.
- **Text is text.** Messages are plain text of up to 8,000 characters and
  32,000 bytes (`Rules.check_text/2`), line breaks stored as `\n`
  whatever the door sent (a multipart form's CRLF included:
  `Rules.newlines/1`; matched on grapheme clusters, so a lone CR directly
  before a CRLF is kept as written). The client draws them as text:
  nothing is ever parsed as HTML.
- **Budgets.** Counted in Postgres, so the same on every machine
  (`Rules.budget/2`): 2,000 messages and 200 MB of images per account a
  day, and 2 GB of images in the whole Workshop (an upload past it is
  refused with a sentence that says so). Per node, on top
  (`Workshop.Limiter`): people may send 30 messages a minute and 600 an
  hour per account, and do 120 other acts a minute (rename, archive, mark
  read, answer); 120 image fetches a minute; 20 uploads a minute. The
  agent may make 240 requests a minute per address and 240 per agent (the
deployer's minute, and each builder's its own). A token that is not the
deployer's spends its address's minute first, and only then, if it has a
minted token's shape, is it looked up: a builder past its address's
minute is answered as a stranger is (404), so the door never says the API
is on. A
  wrong token still spends from the address's budget, and is answered as
  an unknown address even past it (a 429 would tell a stranger the API
  is on). A limiter that does not answer fails open.
- **The agent API** (`<path>/agent/*`) accepts only `Authorization:
  Bearer <token>`. The token is the deployer's when it equals
  `WORKSHOP_AGENT_TOKEN`, compared in constant time
  (`Plug.Crypto.secure_compare/2`), or a builder's when it has a minted
  token's shape and its sha256 is an active builder's (the stored hash
  compared in constant time too; "Agents"). The API is closed by default:
  if the variable is unset or shorter than 32 bytes, every route answers
  as an unknown address for every token, minted ones included, and so
  does a missing, wrong or revoked token, or a builder whose person holds
  no role. It never takes a token from a URL or a query string. It has no
  session and no cookie, so it needs no CSRF check. No token is ever
  logged or sent to a client. A dev server may use a fixed token from the
  host's `config/dev.exs` when the variable is unset; nothing else
  configures one.
- **Kinds at the door.** A builder at a door only the deployer may use
  (a card posted, read, spent or withdrawn; a release written), or
  writing in a thread it does not own, is answered **403** with a code
  (`deployer_only`, `not_your_thread`) and a sentence; the deployer at the
  builder's one door (`handover`) is 403 `builder_only`. Never 404: the
  token is good, and the caller no stranger. A card's or release's door
  refuses a builder before its body is read; every handler asks again.
- **Approvals.** The agent posts a card with a title, a body, up to ten
  images and an opaque `ref`: 1 to 64 letters, digits or `-_.:/#@`, or
  exactly `deploy-` or `merge-` and a full commit id (40 or 64 lowercase
  hex), so the only refs over 64 characters are those two shapes with a
  SHA-256 commit, at most 71 (`Workshop.Rules.check_ref/1`; anything else
  is 422). A ref names one card for good. Only an account with role `owner` can answer
  it (`POST <path>/messages/:id/answer`), and any owner may; a member gets
  404. The answer is stored with the answering owner's id, the role they
  held and the time, and only once: the write is `WHERE approval_state =
  'pending'`, so a second tap, another owner's tap or a race writes
  nothing (409). The write also lands only while the answerer holds
  `owner` at that moment (a role taken between the door's check and the
  write: 404, as for a member). An approval counts whichever owner gave
  it; the card's facts name who did. The agent API has no route that answers a
  card. The checked fact is `bin/workshop approved --card ID --ref REF`
  (it reads `GET agent/approvals/:id` and checks the card, its ref, its
  state, the answerer's role at answer time and that it is not spent);
  the inbox's `approval.approved_by_owner` on an answer line is only a
  hint to go and run it. An approval is used once: the agent spends it
  (`POST agent/approvals/:id/spend`, `spent_at`, set once) and `approved`
  answers 13 for a spent card from then on. Only the deployer posts a
  card, reads its facts, spends or withdraws it (a builder: 403), so who
  may ship is unchanged by builders: the deployer, on an owner's tap.
- **Approved is not shipped.** A card whose ref is `deploy-` and the full
  commit id as git prints it, 40 hex characters or 64 in a SHA-256
  repository (`Workshop.Releases.deploy_sha/1`), is a deploy's: on the people's wire it is `deploy: true`, and once approved
  its `live_in` is the version of the first release recorded with that
  commit (null until then). Its stamp reads "Shipping · approved by
  <name>" until that release lands, then "Live in <version> · approved
  by <name>", a link to the releases. Writing
  the release pushes the card again to its thread (`card`), so open
  pages turn live without a reload. Any other card, once approved, says
  only who approved it. This is drawn from the cards' and releases' rows;
  it decides nothing (the agent's check is still `approved` by card id).
- **Withdrawn.** The agent takes back a card it no longer wants answered
  (`POST agent/approvals/:id/withdraw`, `bin/workshop withdraw`): only a
  pending card (409 otherwise), once (a second call keeps the first
  time), stored as `approval_state = 'withdrawn'` with `withdrawn_at`. The
  write is `WHERE approval_state = 'pending'`, like an owner's answer, so
  of a tap and a withdrawal at once only one lands. A withdrawn card is
  never answered (409 "That card was withdrawn."), never approved and
  never spent; `approved` answers 14. It no longer needs an owner: the
  list's pin, `needs_you` and the bell ask for pending cards only (an
  unread withdrawn card still rings, as "The agent wrote"). Open threads
  swap the card at once (the channel's `card` event). Only the deployer
  can withdraw.
- **Files.** Images only: PNG, JPEG, WebP and GIF, recognised by their
  magic bytes (`Workshop.Image.sniff/1`, which also reads width and
  height and refuses a side over 12,000 px or more than 40 million
  pixels), never by the declared type. No SVG and no HTML. Each file is at
  most 6 MB, a message's images are at most 24 MB together, and a
  person's message holds at most 4 (the agent's, 10). Files are stored in
  Postgres (`bytea`). They are served only to role-holders and the agent,
  with `private, max-age=31536000, immutable` (a file never changes under
  its id, so a reader's own browser keeps it and a reload costs none of
  their 120 file reads a minute; `private`, so no shared cache may keep
  it), `X-Content-Type-Options: nosniff`,
  `Content-Disposition: inline`, `Content-Security-Policy: default-src
  'none'; sandbox` and the sniffed type. What that means after a role is
  revoked or a thread deleted: the person's own browser still holds the
  pictures it already showed them; nothing new is served (the door
  answers as to anyone without a role). Only the four doors that take
  images (a new thread, a message, the agent's message and the agent's
  card) read multipart, up to 25 MB (`Workshop.Web.Body`); every other
  door reads JSON alone and answers a form or multipart body 415. A body
  that cannot be read is 400 "That is not a request.".
- **The agent's images** pass the same checks as a person's, in the same
  functions, with one difference, the count: up to ten on a message or a
  card. An eleventh is 422 "Up to 10 images."; past 24 MB together, 422
  "The images on one message are 24 MB at most.". A file part under any
  name but `images[]` (or the older `image`) is 422. The agent has no
  account, so no day's budget, but its images count against the 2 GB
  store, checked again inside the write's transaction under the store's
  lock.
- **Memory.** An upload is refused before its body is read when the
  account has spent its minute of uploads or already has two in flight,
  or the node has four (`Workshop.Web.Uploads`, `Workshop.UploadSlots`:
  per node on purpose, as memory is; 429 "One upload at a time. Try again
  in a moment."). An agent's multipart posts take slots under a key of
  its own (the deployer's one, each builder's another, so a builder never
  holds the deployer's two). The node's four are shared by everyone:
  builders uploading at once can, for a moment, make another upload
  (anyone's) answer "One upload at a time". Only multipart spends these: words alone go as JSON. The
  answer gives the slot back and removes the request's upload temp files;
  a body parse that raises does both before the exception goes on. The
  files' sizes on disk are judged before a byte is read. The day's and
  the store's budgets are checked inside the write's own transaction under
  an advisory lock for the account (and one for the store when it carries
  images), so concurrent posts cannot overshoot a cap
  (`Workshop.Store.post_budgeted/2`).
- **Numbers.** An id or cursor past 2^62 is "nothing there", never a 500
  (`Rules.parse_bounded/1`).

## Agents

Two kinds of agent read and write through the agent API (docs/agent.md
has their procedures):

- **The deployer**: the host's configured token (`WORKSHOP_AGENT_TOKEN`),
  as there always was. No row, no person; its messages are signed
  "Agent". It may do everything the API offers. A host that mints no
  builder sees nothing change.
- **A builder**: minted by an operator for one person who holds a role
  (`Workshop.Release.mint_agent/2`, `mix workshop.agent mint`; docs/host.md,
  "Agents"). One unrevoked builder a person. It has **no name of its
  own**: people and agents see it as "<its person's username>'s agent",
  derived at every read, so it follows a rename and cannot be chosen to
  pass for the deployer ("Agent") or for anyone else. Its token (`wsa_`
  and 32 random bytes, base64url) is printed once when it is minted and
  stored only as its sha256. It is active while it is not revoked and its
  person holds a role (each request asks again). **Taking the person's
  role only suspends their builder**: granting the role again revives the
  same token and its threads. **Ending a builder is revoking it**
  (`Workshop.Release.revoke_agent/2`): a revoked builder never comes back.

**Who owns a thread** (`workshop_threads.agent_id`, null for the
deployer):

- A thread a person starts is owned by the agent their routing choice
  names ("My agent"): their active builder (`mine`, or `auto` while it is
  online) or the deployer (`main`, `auto` while it is offline, or no
  builder). Decided in one place, `Workshop.Agents.route_for/3`.
- A thread an agent starts (`send --new`) is owned by the agent that
  started it.
- A builder minted for a person takes only the threads that person
  starts **from then on**: their older threads stay the deployer's.
- A thread whose builder is revoked (or whose person lost the role) is
  read as the deployer's from that moment, without a row rewritten; were
  the role granted again, the thread is the builder's again (a revoked
  builder never comes back: a new one is minted, and takes only new
  threads).
- A thread moves only by a person's move ("My agent", moving a thread):
  its starter or any owner, between the starter's own builder and the
  deployer, never to anyone else's builder.

**Who hears what** (the inbox, `wait`): a builder hears people's texts in
the threads it owns, and nothing else (never a card's answer: cards are
the deployer's). The deployer hears people's texts in the threads no
builder owns, every owner's answer to a card in any thread, and every
handover. Asides reach neither. A long poll wakes on anyone's words and
answers only with the agent's own lines.

**Who reads and writes what.** Either kind reads the list and every
thread an agent may read (asides hidden) and the releases. The deployer
writes, names and sets the status line in any thread, posts cards in any
thread (a builder's included) and records releases. A builder writes,
names and sets the status line only in the threads it owns, reads only
their images, and hands their work over; it never posts, reads, spends or
withdraws a card and never records a release (403).

**A builder reads no approval facts.** In a builder's reads a card is a
plain line (`kind: approval`, its title and body as `text`, `approval`
null, no state), an owner's answer to a card is left out (its words say
the outcome), and the list carries no pins, `pending_card` false and no
card state in a preview (an answer is never a preview). The inbox never
held either. The deployer's reads are unchanged.

**Default deny.** Every agent route says which kinds it admits (the
router's `workshop_agent_kinds`: `:both`, `:builder` or `:deployer`); the
door admits a builder only where it says `:both` or `:builder`, so a
route marked otherwise, or not at all, is the deployer's. A test walks
the router and fails on any agent route that names no kinds.

**A builder's writes are guarded at write time.** Its message, handover,
status and rename land only while it is still active and still owns the
thread, checked in the write's own statement or transaction (a message
holds the thread's, the agent's and the person's rows while it writes):
a revoke or a role taken between the door and the write wins, nothing is
written, and the answer is the unknown answer (it is nobody now).

**A handover** (`POST agent/handover {thread_id, ref, text}`, `bin/workshop
handover`): a builder gives the work of a thread it owns to the deployer.
It is a message of `kind: handover` in the thread, signed with the
builder's name, carrying its `ref` (1 to 120 letters, digits or
`-_.:/#@`: a pull request and its full head commit, say) and its words:
people see a quiet block ("Bo's agent handed this to the deploying
agent", the ref, the words); the deployer's inbox gets one line. The
thread stays the builder's. **A handover is information, never an
approval**: it is not a card, it answers nothing, it rings no bell and
counts in no unread count, and the deployer treats the pull request it
names as a member's change (docs/agent.md).

**What people see.** Each agent's messages carry its name: a builder's
("Bo's agent") before its AGENT chip, the deployer's chip alone as always.
Two agents' messages are never one group. A thread a builder owns says so
in the line under its title, "Listening: Bo's agent", before the status or
the last activity, in a line of fixed height (nothing moves); a thread
the deployer owns draws that line as it always did. A status line says
who set it (`status.agent`: the builder, or null for the deployer): in a
builder's thread it reads "Bo's agent: Working ..." or "Agent: Deploying
..."; in the deployer's, as it always did. The list's preview names the
builder ("Bo's agent: ...").

## My agent

Each role-holder has a "My agent" view in the page (`<page_path>/agent`,
the gear by the Inbox tabs; no overlay) and the people's doors behind it
(`Workshop.Handlers.MyAgent`; every one behind the same door as every
people's route, so 404 for a guest, an account with no role and a
read-only view; every write behind the host's forgery protection).

**Online.** Each inbox poll records that its agent checked in (the
deployer too): `workshop_presence`, written at most every twenty seconds
a node per agent (`Workshop.Presence`). An agent seen within the online
window, sixty seconds by default (`config :workshop, online_window_s:`,
host config only), is online. `bin/workshop wait` long-polls about every
25 s, so a running loop is online and a stopped one is offline within a
minute. People see it in the panel ("Online", "Offline · last seen 5 min
ago") and in a thread's head ("Listening: Bo's agent · offline"); routing
uses it.

**The routing choice** (a person's, `workshop_agent_prefs`) for the
threads they start: `auto` (the default), `mine` or `main`.

| choice | builder online | builder offline | no builder |
|---|---|---|---|
| `auto` | the builder | the deployer | the deployer |
| `mine` | the builder | the builder | the deployer |
| `main` | the deployer | the deployer | the deployer |

**Moving a thread** (`POST <path>/threads/:id/agent {to: mine|main}`, a
button at the end of the line under the thread's title): the thread's
starter or any owner moves it between the starter's own builder (`mine`;
422 when the starter has none, or the thread was started by an agent) and
the deployer (`main`); anyone else is told it is not there (404); a
builder's token opens no people's door. The move writes a quiet line in
the thread ("Moved to the main agent by Ann", `kind: move`) and puts it
in the new agent's inbox (the thread, who moved it): it is information,
never an approval, and never an instruction. **It takes effect for what
is written after it**: each person's message is routed, as it is written,
to the agent that owns its thread then (`workshop_messages.routed`,
`routed_agent_id`), so a line written just before a move stays with
whoever had the thread (and, if that builder is later revoked or
suspended, falls to the deployer). Card answers still go only to the
deployer. A move's line is a message row: it has its own budget (six a
minute and thirty an hour a person) and also spends from the person's
posts and their day's budget (429, nothing written, past any); it is a
system line, so it counts in nobody's unread and rings no bell. A thread
that holds only asides is not moved (422 "Nothing here is for an agent
yet."): a move never makes it an agent's. Who listens to a thread (its
`agent`, online or not) is every reader's; its starter's own agent
(`starter_agent`) is told only to a reader who may move it (its starter,
an owner), and never to an agent or on a channel.

**Adding an agent.**

- **An owner adds their own** (`POST agents/mine`, after a confirm step):
  minted at once.
- **A member asks** (`POST agents/requests`); any owner approves or
  declines it from their own panel (`.../approve`, `.../decline`), once.
  Approving stores only the approval: no token exists yet. The member's
  panel then offers "Show my token" (`POST agents/reveal`), which mints it
  at that moment, re-checking under the request's lock that it is
  approved, that its approver is an owner **now** (else the approval is
  void: ask again) and that the member holds a role now. **An approval
  lasts a day**: past it, it is as if never approved, and the member may
  ask again. Owners see approvals not yet shown in their panel and any of
  them may cancel one (it rings the bell as a decline does); of a cancel
  and a reveal at once, one lands.
- Either way the token is in **that one answer only** (`private,
  no-store`, like every answer): never stored in clear (only its sha256),
  never logged, never put in a URL, never broadcast, never in any other
  answer or bell note. The panel shows it once with a copy button and the
  setup lines, and says that leaving the view loses it.
- **Removing**: anyone their own (`POST agents/mine/revoke`), an owner
  anyone's (`POST agents/:id/revoke`).
- **The bell**: every add, request, approval, decline, cancelled approval
  and removal rings
  every owner's bell (but the one who did it) and the person it is about
  ("Ann added an agent", "Bo asked for an agent", ...): an agent never
  appears quietly (`workshop_agent_events`, read marks in
  `workshop_agent_event_reads`). Each note is written in the same
  transaction as the act (an agent never exists without its note), and an
  owner's own add re-checks, inside that transaction, that they are still
  an owner.
- **Limits**: an account adds at most three agents a day and asks at most
  three times a day (counted in Postgres), and every act spends its
  minute of acts. One unrevoked builder a person still holds (the unique
  index); nothing here makes a deployer or changes an agent's kind; the
  operator tasks are unchanged; and unsetting `WORKSHOP_AGENT_TOKEN` still
  closes every builder.

## The rows

`Workshop.Migration` v1, v2 (which only drops v1's one-owner index), v3
(asides, tags and reactions), v4 (thread names), v5 (agents), v6
(reaction notes), v7 (my agent), v8 (pins), v9 (an owner's Telegram), v10
(the knowledge base before docs: its tables stay, unread; "Docs", below),
v11 (a release's `sha` may be a SHA-256 commit), v12 (docs; their rows
are in "Docs", below) and v13 (saved queries; "Queries and charts",
below; docs/host.md, "The migration"):

| table | what |
|---|---|
| `users.workshop_role` | `owner` \| `member` \| null (a check); any number of owners since v2 (v1 had a one-owner index), unless the host kept that index (`keep_one_owner_index: true`, docs/host.md, "Keeping one owner"): then one owner at most until `Workshop.Migration.allow_several_owners/1` |
| `workshop_threads` | title, `created_by` (null: the agent), `archived_at`, `last_message_at`, the agent's status (`status_state`, `status_text`, `status_at`), `named` (v4: a person named it); v5: `agent_id`, the builder that owns it (null: the deployer; a builder no longer active reads as null), and `status_agent_id`, the builder that set the status (null: the deployer) |
| `workshop_messages` | the id is the cursor; `author_kind` user\|agent (`user_id` null for the agent); `author_role`; `kind` text\|status\|approval\|answer; `body`; `replies` (up to 4, each at most 40 characters, agent only); card fields (`approval_title`, `approval_ref`, `approval_state` pending\|approved\|declined\|withdrawn, `answered_by`, `answered_at`, `answered_role`, `spent_at`, `withdrawn_at`); `answer_of` (an answer's card); `aside` (v3: a person's text that tags someone; a check keeps it to those); v5: `agent_id` (the builder that wrote an agent's text, status line or handover; null: the deployer; never on a card, a check) and `handover_ref`; `kind` may be `handover` (an agent's, with its `agent_id` and ref, a check); v7: `routed` (boolean, not null, default false: rows before v7 are false and read by the thread's owner now) and `routed_agent_id` (whose inbox a person's message was for when written; null the deployer), `kind` may be `move` (a person's: they moved the thread) with `move_agent_id` (the builder it went to; null the deployer; only on a move, a check) |
| `workshop_presence` | v7: `key` (`deployer` or `builder:<id>`, the key) and `seen_at`: when that agent's loop last checked in |
| `workshop_agent_prefs` | v7: `user_id` (the key), `route` (`auto` \| `mine` \| `main`, a check), `updated_at`: a person's routing choice for the threads they start; goes with the account |
| `workshop_agent_requests` | v7: `id`, `user_id`, `state` (`pending` \| `approved` \| `declined` \| `revealed` \| `void`, a check), `decided_by`, `decided_at`, `agent_id` (the agent it became), `inserted_at`; one open (pending or approved) a person (a unique partial index). No token is ever stored here |
| `workshop_agent_events` | v7: `id`, `kind` (`added` \| `requested` \| `approved` \| `declined` \| `removed` \| `cancelled`, a check), `actor_id`, `subject_id`, `agent_id`, `inserted_at`: what rings the owners' bells about agents |
| `workshop_agent_event_reads` | v7: `user_id` (the key) and `last_event_id`: a reader's mark in those events |
| `workshop_agents` | v5: `id`, `kind` (`builder`, a check: the deployer has no row), `user_id` (the person; null once the account is gone), `token_hash` (sha256, 32 bytes, unique), `inserted_at`, `revoked_at`; one unrevoked a person (a unique partial index). No name column: a builder is shown as "<username>'s agent" |
| `workshop_tags` | v3: `(message_id, user_id)` (the key) and `written`, the tag as it stands in the words; goes with its message and with the account |
| `workshop_reactions` | v3: `(message_id, user_id, reaction)` (the key: one of a kind per person per message) and `inserted_at`; goes with its message and with the account |
| `workshop_files` | `message_id`, sniffed `content_type`, `size`, `width`, `height`, `bytes` |
| `workshop_reads` | `(user_id, thread_id) -> last_read_message_id` (it only moves forward); v6: `reactions_seen_at` (timestamp, not null; its default the moment of the migration, so every reaction before it counts as seen): until when the reader has seen the reactions on their messages in the thread |
| `workshop_pins` | v8: `(user_id, thread_id)` (the key) and `pinned_at`: a thread a person pinned for themselves; goes with the account and with the thread |
| `workshop_telegram` | v9: `user_id` (the key; an owner's), `token_box` (their bot's token sealed: AES-256-GCM, never in clear), `bot_username`, `chat_id` (the private chat paired; null until then), `code_hash` and `code_expires_at` (the waiting pairing code's HMAC; null when none), `enabled`, `excerpt`, `problem` (`refused`, or null), `updated_at`; goes with the account, and with the owner role ("Telegram") |
| `workshop_releases` | one row per deploy: `version` (`v553`, unique) and its `number`, `sha` (the full commit: 40 lowercase hex, or 64 in a SHA-256 repository; a check, relaxed to both in v11), `body`, `thread_ids` (bigint[]), `shipped_at`, `inserted_at`, `updated_at` |

An owner's answer is a row of its own (`kind = 'answer'`, body "Ship it"
or "Not yet"), so the agent's cursor picks it up. Its meaning comes from
the card's state, never from the words in it.

The decisions are `Workshop.Rules`, `Workshop.Image`, `Workshop.Releases`,
`Workshop.Wire` and `Workshop.Handlers.*`; the IO is `Workshop.Store`.

## Asides

People talk to each other in a thread too. `@` followed by the username
of a current role-holder (owner or member) is a **tag**
(`Workshop.Rules.tags/2`): matched without regard to case, the longest
name first (a username may hold spaces), the `@` at the start of the words
or after a character that is not a letter, digit or `_`, and the name not
running on into one. `@` followed by anything else is plain text. Whom a
message tags is decided when it is written, against the role-holders then,
and stored by account (`workshop_tags`): a later rename does not break it
(people see the name as it is now), and a name that stops being a
role-holder's is plain text in what is written after.

A message with at least one tag is an **aside**. People see it in the
thread as any message, marked as an aside, its tags as chips. Tagging
yourself makes an aside too, and notifies nobody.

**Asides are hidden from the agent, completely.** No door of the agent
API returns one or anything of one: the inbox (and so `bin/workshop
wait`) passes over it, and the cursor with it (`id > cursor` finds the next
message the agent may read; `latest_id` is never an aside's); a thread's
messages leave it out (a page is still fifty of the others); a list's
preview, last message, unread count and order are of what the agent may
read; its images are 404 at `agent/files/:id`; its id is no card. Posting
one never wakes the agent's long poll, and it changes nothing the agent
owes (its status, its cards). A thread whose messages are all asides is
not there for the agent at all (404 at every door that names it, left out
of its list, refused as a release's thread) until someone writes a plain
message in it. Such a thread, started without a title, is titled "Aside",
never from its words, so the title the agent later reads holds nothing of
it. An aside is still Workshop content: only role-holders read or write
one, at the same doors as every other message.

The tagged person's bell rings ("`<name>` left you a note", the thread's
title under it; "The bell"). Others' unread counts in the list count an
aside like any message in the thread (it is people's to read); their
bells do not ring for it.

## Thread references

`#` followed by a thread's id (`#12`) in a message's words is a
**reference** to that thread (`Workshop.Rules.refs/1`): the `#` at the
start of the words or after a character that is not a letter, digit or
`_`, the id's digits without a leading zero and not running on into a
word (`a#12`, `#12b`, `#0`, `#012` are plain text), at most twenty a
message. The stored form is the id, never the title: titles change and
hold spaces and punctuation; `#12` survives plain text, copy and paste,
and can be typed by hand.

On people's wire each text carries `refs`: `[{id, title}]` for each
referenced thread that exists (archived or not), its title as it is now,
read with the message (so a rename shows on the next read, and live on
open pages). A reference to no thread is not in `refs`, and stays words.
People's client draws each as a chip with the title, a link to the
thread.

A reference is words and nothing more: it is not a tag, so it never makes
an aside (an aside that holds one is still an aside), rings no bell and
moves no unread count anywhere. The agent reads the words as written
(`text` holds `#12`; its wire carries no `refs`), and reads thread 12 by
`GET agent/threads/12` (`bin/workshop thread 12`), which is 404 for a
thread holding only asides, as ever.

## Thread names

A thread's title is its name. A new thread is titled as typed, else from
its first words (cut with an ellipsis), else "Aside". The agent gives it a
better one, by convention a short slug (two to four lowercase words joined
with hyphens, `dark-mode-contrast`; docs/agent.md), and people rename
it as they like; a name is any title `Workshop.Rules.check_title/1` allows
(one line, at most 80 characters).

**`wrong-<number>` is kept for correction threads** (any case, trimmed;
`Workshop.Rules.reserved_title?/1`): only the server names a thread so,
when a dispute opens one. A title typed so is not taken (a new thread
takes its words' title; words that are just `wrong-<number>` make "New
thread"), and a rename to it, by an agent or a person, is refused, 422,
"wrong-<number> is kept for correction threads." (Such threads came from
the knowledge base before docs; the name stays kept, and an old
correction thread is renamed and moved like any other.)

**People's names win.** A thread remembers whether a person has named it
(`named`): a title typed when making it, or a rename (`POST
threads/:id/title`: the thread's maker or an owner, as before). The
agent's rename (`POST agent/threads/:id/title`, `bin/workshop rename`) is
refused once it is set: 409 `named`, "A person named this thread.", the
name unchanged (exit 15). Either rename is said live as a rename is
(`thread` on the thread's channel, a `thread` line on the lobby); neither
is a message, so neither moves an unread count, a bell, the activity or
the agent's cursor.

## Reactions

Any role-holder may react to a text (a person's or the agent's) or a card
with one of a small fixed set: thumbs up, thumbs down, laughing, heart,
fire, eyes, skull. The set is defined once, in `Workshop.Rules.reactions/0`
(stored by key; the glyphs travel to the client on the thread's answer,
written in the source as escapes). One reaction of each kind per person per
message (the table's key); `POST <path>/messages/:id/react {reaction}`
puts the reader's on, or takes it back when it is there. Everyone with the
thread open hears it at once (`reactions` on the thread's channel).
Reactions are people's alone: never on the agent's wire, never an unread
count, never a change in the list's order, never a wake-up. A person's
reaction to another person's text is a bell note for its author ("The
bell"); a reaction to your own text, to the agent's or to a card tells
nobody.

## Typing

While a person types in a thread, the others with it open see their name
and three dots. The client sends `typing` up the thread's channel at most
once every 2.5 s while its reader types; the server relays it to the
thread's other subscribers only (never back to the sender's own sockets)
as `{user_id, name, typing: true}`, the name read from the account (never
from the request), after asking the rule again; it is never stored and
never reaches the agent. A socket relays at most one each 0.4 s and an
account forty a minute (the rest are dropped). Receivers forget a name
five seconds after its last ping, at once when that person's message
lands, and when their socket leaves (`typing: false`).

## Live

- `workshop:<thread id>` pushes `message`, `card` (an answer, a
  withdrawal, or a deploy's card gone live with its release), `status`,
  `thread` (a rename), `reactions` (`{message_id, reactions}`) and
  `typing` (`{user_id, name, typing}`; "Typing"). `typing` is the one
  event a client sends up a channel. `workshop:lobby` pushes
  `activity`: one line per message anywhere (`{thread_id, title,
  message_id, at_ms, kind, author_id, preview}`), and per rename
  (`kind: "thread"`), archive, unarchive, status, withdrawal and release
  (`{kind: "release", version}`). A reader's own lobby channels (every
  tab of theirs, and nobody else's) also hear `read` (`{thread_ids}`)
  when their read marks move (`POST threads/:id/read`, `POST bell/read`;
  `workshop_reader:<user id>` on the PubSub), and `note` (`{thread_ids}`)
  when someone reacts to their text or takes it back ("The bell"), so
  each bell asks its count again, and `pinned` (`{thread_id, pinned}`)
  when they pin or unpin a thread ("The list", Pins), so each of their
  pages moves it at once. All through the PubSub, so every machine hears them. There is
  no per-node state.
- The channel asks the rule again every minute, before every push, and at
  once when the account's role changes (`workshop_role:<id>` on the
  PubSub); one that no longer holds leaves.
- The agent's inbox read subscribes to `workshop_inbox` (PubSub) and waits
  in its own request process, up to 25 s, holding no database connection.
- The agent's status shows for 15 minutes unless it is said again; `idle`
  clears it at once. `queued` is the exception ("Work in hand"): it stays
  until the agent says otherwise or the thread is archived. A status is
  said on the thread's channel and on the lobby (`kind: "status"`), so a
  list row shows it with the thread closed.

## Work in hand

Two of the agent's states say what is being worked on, for each thread:
`building` (the work is being done now; shown as "Working") and
`queued` (taken on, not started, held behind other work; its words say
behind what, e.g. "behind the login work"; shown as "Queued"). A
`building` expires after fifteen minutes like every status, so an agent
that stops does not leave "Working" behind; a `queued` one does not
expire (`expires_at_ms` null): it stays until the agent sets another
state or clears it (`idle`, `bin/workshop status --clear`), or someone
archives the thread (which clears its status). Both are on the thread
(`status`) in people's list and the agent's, so a session can see what it
left queued. People's list rows show either as a small mark and one word
on the second line (the words in the tip), the thread's head as its
status line. There is no order or overview by state yet.

## The list

A page is 30 threads, newest activity first, keyed on (activity, id): however
many threads anyone makes, every older one is a page or two away. Every
owner's first page (and the agent's) leads with every thread holding a
card that waits for an owner, **archived or not** (`needs_you` for every
owner, `pending_card` for all); no later page repeats them. A card waits
for the owners together: once one answers it, it leaves every owner's
pins. Each line
carries the newest text, card or answer as `preview` (a status line is
none), the unread count (texts and cards by others after the reader's
mark), and the agent's status while it works. On people's list each line
also carries what happened in the thread: `messages` (its texts and
cards, asides included; never a status line, an answer or a reaction),
`releases` (how many releases name it) and `participants` (`[{id,
name}]`: each person who has written a text in it, asides included, the
first to write first, with their name now; never the agent). They are
aggregates in the list's own query (a subquery each over the thread's
rows, by the `(thread_id, id)` index), so a page costs no query per row.
The agent's list carries none of them.

**Pins.** Any role-holder pins any thread for themselves (`POST
threads/:id/pin`, `/unpin`; idempotent; one act of their minute). A pin
is the reader's alone (`workshop_pins`, v8): nobody else's list changes,
nobody else reads it, and the agent has none and sees none (its list is
byte for byte what it was). On the reader's list their pins come first,
among themselves in the list's own order (newest activity first), then
everything else as before. With the waiting cards, the reader's first
page is: their pinned threads whose card waits for an owner, their other
pins, the other threads whose card waits (an owner's, as above), then
the rest. **The filter wins:** a pin counts only inside the list being
shown. With archived threads hidden, an archived pinned thread is not
there (if its card waits, it is in the waiting block as any owner's,
unpinned there); with `?archived=all` or `?archived=1` the pins (archived
or not) lead that view. Archiving keeps the pin: the thread leads the
archived views, and the open list again once unarchived. Each line says
`pinned` (people's list only), and a thread's answer `pinned` beside its
`thread`.

Paging stays a keyset: a person's order is (pinned, activity, id) and
their cursor `<pinned 0|1>_<us>_<id>` (the agent's stays `<us>_<id>`; a
two-part cursor on a person's list reads as past their pins). With no
change between pages every thread is on exactly one page. A pin added
between pages to a thread already shown puts it behind the cursor (never
shown twice); one added to a thread not yet shown puts it behind the
cursor too, and the reader's pages learn it from the live `pinned` line
(the list inserts it at the top, or asks the first page again). A pin
taken off between pages can show its thread again on a later page; the
client keeps one row a thread. The waiting cards stay one block on the
first page only. More than a page of pins: the waiting block comes after
the pins on the first page.

Said live only to the reader's own lobby channels (`pinned`, `{thread_id,
pinned}`, as `read`): nobody else hears it, and no unread count or bell
changes.

**Archived threads.** Archiving (the thread's maker or an owner) takes a
thread out of everyone's list; un-archiving (the same people) puts it
back. `?archived=all` is the open and the archived threads together, by
activity, with the owners' pins first on the first page; `?archived=1` is
the archived threads alone, with no pins. An archived thread opens and
may be written in, and stays archived. A card waiting in an archived
thread is still pinned on every owner's open list and still rings every
owner's bell.

## The bell

`Workshop.Bell.notes/3` lists, for a role-holder, each thread where the
agent wrote a message or a card, or where someone else left them a note
(an aside that tags them), since they last read it: the newer of the two
says what the entry is. "`<name>` left you a note" for a note (`note:
true`), "The agent asks to ship" for a card still waiting, else "The agent
wrote", the thread's title under it, the path `<page_path>/t/<id>`. A note
in an archived thread rings while it is unread. For every owner a thread
whose newest agent message is a waiting card stays even once archived.
Unread counts and read marks are each reader's own: one owner reading a
thread does not quiet it for another.

**What rang.** Each entry carries `excerpt`, the words of what rang: the
first line of the agent's text (a card's title), "`<name>`: `<first
line>`" for a tag note, "`<glyph>` `<first line>`" of the reader's text
that was reacted to; "Photo" for words that are only an image; at most
200 characters, as the list's preview (`Workshop.Bell.excerpt/1`). People's
bell door only: the agent never reads the bell.

**Reaction notes.** Someone else's reaction to a text the reader wrote is
a note too: "`<name>` reacted `<glyph>` to your message" (to "your
messages" when it was on more than one), or, when two or more people
reacted since the reader last saw them, "`<newest name>` and N others
reacted to your messages" (`note: true`). One entry per thread, as ever:
the newest by its moment of the agent's news, a tag note and a reaction
note says what the entry is (a reaction is no message, so the three meet
on time, not on ids). A reaction note is unread while a reaction on the
reader's texts there is newer than `workshop_reads.reactions_seen_at`
(v5), which moves forward when the reader opens the thread (their read
mark, `POST threads/:id/read`, sets it to now) and when the bell's panel
shows it (`POST bell/read`, up to the moment shown). A reaction taken back
is gone from the rows, so a note it alone made goes with it (read or
not); one already read does not ring again. The author's own lobby
channels hear `note` (`{thread_ids}`, on `workshop_reader:<id>`, like
`read`) on every reaction put on or taken off their text, so their bell
asks its count again wherever they are. None of it is a message: the
list's unread counts and order do not move, and no agent door carries
it.
`Workshop.me/1` returns `%{role, unread}` for the host's `/me` (`unread`
counts those threads, notes included).

The library draws the bell too (`Workshop.Bell` in the client half,
docs/client.md "The bell"), on two people's doors: `GET bell` (the
entries, twenty a page, and the count) and `POST bell/read` (what the
panel showed, each thread read up to its `at_ms`, so news landing after it
still rings). It is live through the lobby: any message, card, archive or
rename, and the reader's own `read` and `note`, make it ask the count
again. A host
may still draw its own from `Workshop.Bell.notes/3`.

## Telegram

Each owner may also have their bell sent to Telegram, through a bot of
their own (never the host's, never shared): a card in "My agent" for an
owner only (`Workshop.Handlers.Telegram`, `Workshop.Telegram`; the host
turns it on, docs/host.md, "Telegram").

**Connecting.** The owner makes a bot with Telegram's @BotFather and
pastes its token. The token must be digits, a colon and 30 to 64 URL-safe
characters before anything else happens (it is put in a request's path,
so nothing else ever reaches one); the server then asks Telegram who the
bot is (`getMe`), seals the token (AES-256-GCM under a key derived from
the host's secret, bound to the owner's account: a box copied to another
account, or read with another key, does not open) and stores it with the
bot's username. The answer carries the bot's `@name` and a pairing code,
never the token; no later answer, broadcast, bell note or log line holds
it either.

**Pairing.** The code is eight characters from an alphabet without
look-alikes (about 40 bits), drawn from a strong random source by
rejection sampling (no letter likelier than another), stored only as an
HMAC-SHA256 under a key derived from the host's secret (its own
derivation, not the sealing key: a row or a query log cannot be turned
back into the code by trying every code), and lives 15 minutes; a new code replaces the last.
The owner sends it to their bot in a private chat (or opens the bot by
its link, `t.me/<bot>?start=<code>`, which sends `/start <code>`). The
panel then checks on its own every four seconds for a minute, and on
Check: the server reads the bot's latest hundred updates (`getUpdates`)
and takes only a **message** (not an edit, not a channel post) in a
**private** chat, from a person (not a bot), whose words are the code,
compared by digest in constant time. That chat is bound, in one
statement that also clears the code, so a code binds once; a stranger who
writes to the bot never becomes the destination. A test message goes
there at once. A bot whose updates go to a webhook cannot be read this
way (409, said).

**What is sent.** Exactly what makes a bell entry for that owner, and
nothing more: every write that rings a bell goes through one function,
`Workshop.Bell.rang/1` (the agent's text or card, an aside tagging them,
a reaction on their text, an agent added, asked for or answered: "The
bell"); for each owner whose Telegram is on, the background queue reads
the entry their bell now shows for that thread (`Workshop.Bell.entry/2`;
for an agent event `agent_entry/2`) and, while it is unread, sends one
plain-text message (no `parse_mode`: a title is never markup) of its
lines. Telegram still turns URLs, `t.me/...`, `@names` and `/commands`
in plain text into links, so every line but the last is **defanged**
(`Workshop.Telegram.defang/1`): `://` becomes `[:]//`, a dot inside a
word (and the dots IDNA reads as one) `[.]`, `@` before a name the
fullwidth `＠`, a `/` that starts a word the fullwidth `／`. That replaces
the characters those entities are made of, by visible stand-ins, rather
than relying on an invisible character Telegram might skip; it rests only
on Telegram's links, mentions and commands being spelt with the ASCII
characters, and was never checked against Telegram's real detector.
Only the last line, the link to the entry from the host's origin, links:

```
The agent wrote                      the bell's line: who wrote, or what happened
dark-mode-contrast                   the thread's title (or "My agent")
https://app.example.com/workshop/t/12   the link, from the host's public_origin
```

No message's words by default. The owner's "Include an excerpt" switch
adds the bell's excerpt (its first line, at most 200 characters) as a
third line. A card is "The agent asks to ship" and its title in the
excerpt: never its body. **An entry the owner has already read is not
sent**: with the thread open on their page when the agent writes, their
page marks it read at once, and if that lands before the queue reads the
entry (usually within milliseconds; it is a race, not a promise), no
message goes. An archived thread's text, a status line, a
handover, an answer, a move, their own aside or reaction: no entry, no
message. The link's origin is the host's configuration, never a
request's `Host` header. Every call of `rang/1` is made after its write
has committed (never inside a transaction), so the queue always reads
the entry the write made.

**Delivery.** From a queue on each node (`Workshop.Telegram.Outbox`),
never in a request's or a broadcast's way: at most 500 jobs wait,
counting those waiting to be tried again; past that the oldest queued
one is dropped (or the newest, when every place is a retry's), counted
and said in a warning at most once a minute; one call at a time, each in a task stopped if it overruns; a 5xx
or a network failure is tried again, four tries in all, waiting 1, 2 then
4 s, and a 429 waits Telegram's `retry_after` (at most a minute); then it
is dropped. A 401 or 403 (the token revoked, the bot blocked) turns that
owner's delivery off and the card says why; turning it on again tries
again. Where a message goes is asked again as it leaves: an owner who is
no longer one, a switch turned off or a bot removed, and nothing is sent.

**Switches and removing.** "Send my bell here" turns delivery off
without forgetting the bot or the chat; "Include an excerpt" as above;
Remove deletes the token and the chat. **An owner's Telegram is an
owner's alone**: making them a member or taking their role (the
operator tasks, `Workshop.Roles`) deletes the row, deleting the account
deletes it (`ON DELETE CASCADE`), and every send asks the role again, so
a role changed by any other means sends nothing either. Every write of
the row (a bot connected, a code, a pairing, a switch) lands only while
the account is an owner, in the same statement, so a demotion while
Telegram was being asked wins. A role taken by raw SQL leaves the row in
place (sending nothing); granted the owner role again, that owner finds
their old bot connected.

## The API

People, under `path` (default `/papi/workshop`); every answer is
`private, no-store`; every door is a role-holder's only:

| | |
|---|---|
| `GET /?before=` | `{role, me, shortcuts, threads, more, people, skills}`: a page of 30 threads not archived, newest activity first; `more` is the next page's cursor (`<pinned>_<us>_<id>`; "The list", Pins) or null; `people` the role-holders a message may tag (`[{id, name}]`); `skills` how many library skills `GET skills` shows ("Skills"; absent before 0.7.0). Each thread `{id, title, archived, last_message_ms, last_message_id, unread, status, needs_you, pending_card, preview, messages, releases, participants, pinned}` ("The list"); `preview` is `{agent, author_id, name, text, images, card}` |
| `GET /?archived=all&before=` | the same shape (`archived: "all"`): open and archived together, an owner's pins first |
| `GET /?archived=1&before=` | the same shape (`archived: true`), archived only, no pins |
| `POST /threads` | a new thread and its first message (`text`, `title?`, `client_ref?`, plus `images[]` as multipart; words alone as JSON): `{message, thread}` |
| `GET /threads/:id?before=` | `{role, me, thread, shortcuts, messages, more, people, reactions, pinned}` (`pinned`: the reader's own pin): fifty a page, oldest first; `more` a boolean; `people` as the list's; `reactions` the set (`[{reaction, glyph, label}]`) |
| `POST /threads/:id/messages` | a message (as above) |
| `POST /threads/:id/title` | `{title}`: `{thread}` (the maker or an owner); the thread is named by a person from then on ("Thread names") |
| `POST /threads/:id/archive` | `{}` (the maker or an owner) |
| `POST /threads/:id/unarchive` | `{thread}` (the maker or an owner) |
| `POST /threads/:id/read` | `{message_id}`: the reader's mark moves forward |
| `POST /threads/:id/pin`, `POST /threads/:id/unpin` | `{}`: the reader's own pin on or off, idempotent; any role-holder; one act; a thread that is not there 404. `{thread_id, pinned}` ("The list", Pins) |
| `POST /messages/:id/answer` | `{answer: approve\|decline}`: an owner only (any owner); once, whoever answers (409 after, for every owner); a withdrawn card is 409 "That card was withdrawn." `{card}` |
| `POST /messages/:id/react` | `{reaction}`: the reader's reaction of that kind on a text or a card, on, or off when it is there (any role-holder); a kind outside the set is 422; any other message, or none, 404. One act. `{message_id, reactions}` |
| `GET /files/:id` | an image |
| `GET /releases?before=` | `{live, releases, more}` |
| `GET /bell?before=` | `{unread, items, more}`: the bell's entries, newest first, twenty a page, each older than `before` (epoch ms, compared as each entry's `latest_ms`; a `before` that is not a bounded whole number: no items). An item is `{kind: "workshop", subject, note, line, excerpt, sub, path, latest_ms, unread, card}` (`subject` the thread id; `note`: someone left the reader a note; `card`: a card still waiting, "The agent asks to ship") |
| `POST /bell/read` | `{items: [{subject, at_ms}]}` (at most 50; `kind` may ride along): each thread read up to its newest message at or before `at_ms`, and an agent entry (`agent-<id>`) read up to it, never past the newest agent event the reader may see (an id from the future marks nothing ahead; none, nothing written); one act. `{unread}` |
| `GET /skills` | `{version, skills}`: the library's skills, read only, by name, each `{name, description}` (`name` as agents load it, `workshop-<name>`). One act ("Skills") |
| `GET /skills/:name` | `{version, skill: {name, description, body, references, sources}}`: one skill in full (`references` and `sources` `[{file, text}]`); an unknown name 404. One act |
| `GET /agents` | the "My agent" panel: `{me: {id, role, agent, route, request}, deployer: {name, online, last_seen_ms}, requests, agents}` (`agent` `{id, name, online, last_seen_ms, threads}` or null; for an owner `requests` the pending ones and `agents` every unrevoked builder, else both empty). Never a token |
| `POST /agents/mine` | an owner adds their own builder (a member: 404; one already: 409; three a day: 429). `{agent: {id, name}, token}`: the token's one appearance |
| `POST /agents/requests` | a member asks for one (an owner: 409; one open, or an agent: 409; three a day). `{request}` |
| `POST /agents/requests/:id/approve`, `/decline` | an owner answers a pending request, once (409 after; anyone else 404). Approving stores no token. `{request}` |
| `POST /agents/requests/:id/cancel` | an owner takes back an approval its member has not shown (409 otherwise; anyone else 404). `{request}` |
| `POST /agents/reveal` | a member whose request was approved: minted now, after re-checking the approver is an owner and the member holds a role (409 otherwise). `{agent, token}` |
| `POST /agents/mine/revoke`, `POST /agents/:id/revoke` | the reader's own builder; an owner, anyone's (anyone else: 404). `{}` |
| `POST /agents/route` | `{route: auto\|mine\|main}`: the reader's choice for the threads they start. `{route}` |
| `POST /threads/:id/agent` | `{to: mine\|main}`: move the thread (its starter or an owner; anyone else 404). `{message, thread}` |
| `GET /telegram` | an owner only (anyone else 404): `{telegram: {available, state: none\|pairing\|connected, bot, enabled, excerpt, problem: null\|refused\|unreadable, code_expires_ms}}` ("Telegram"). Never the token or the chat |
| `POST /telegram/token` | `{token}`: shape checked (422), the bot asked (`getMe`; 422 when Telegram does not know it or does not answer), sealed and stored; any paired chat forgotten. `{telegram, code}`: the pairing code, in this answer only |
| `POST /telegram/code` | a fresh pairing code (409 `no_bot` without a bot). `{telegram, code}` |
| `POST /telegram/check` | the bot's latest updates read for the code (409 `no_code`, `code_expired`, `webhook`, `unreadable`). `{telegram, found}`; found, the chat is bound and a test message sent |
| `POST /telegram/settings` | `{enabled, excerpt}` (booleans; 409 `no_bot` without a bot). `{telegram}` |
| `POST /telegram/remove` | the token and the chat deleted. `{telegram}` |

Every Telegram door spends the owner's minute of acts and their own
minute of thirty Telegram acts (each may call Telegram); 409
`unavailable` while the host has not turned Telegram on.
| `GET /docs...`, `POST /docs...`, `GET /doc-tags`, `POST /doc-tags...` | Docs ("Docs", the wire) |

A thread on the people's wire carries `agent`: null while the deployer
owns it, `{id, name}` while a builder does. A message on the people's
wire is `{id, thread_id, kind, author: {kind, id, name, role}, body,
replies, card: {title, ref, state, answered_by,
answered_at_ms, withdrawn_at_ms, deploy, live_in}, answer_of, images: [{id, url, type,
size, width, height}], at_ms, client_ref, aside, tags: [{id, name, written}],
reactions: [{reaction, count, by: [{id, name}]}], refs: [{id, title}], handover_ref}`
(`reactions` in the set's order, only kinds left at least once). An
agent's `author` is `{kind: "agent", id: null, name, role: null,
agent_id}`: its name (a builder's, else "Agent") and `agent_id` (null for
the deployer). `kind` may be `handover`, with its `handover_ref`. A shortcut is `{label,
action: send|attach}`. Errors are `{ok: false, error: {code, message,
retry_after_s?, current?}}` with 404, 409 (`current`: a doc's latest
version, when `base` was behind), 415, 422, 429 or 400.

The agent, under `<path>/agent`:

| | |
|---|---|
| `GET whoami` | either kind (its poll does not count as a check-in; the inbox does): `{agent: {id, name, kind}, works_for}` (`kind` `deployer` or `builder`; the deployer's `id` and `works_for` null, its name "Agent"; a builder's `works_for` its person's username) |
| `GET inbox?after=<id>&wait=<0..25>` | the agent's own lines after the cursor, never an aside ("Agents", who hears what): `{messages, cursor, latest_id}` (`latest_id` the newest message an agent may read). A message is `{id, thread_id, thread_title, kind, author, author_id, name, role, text, replies, file_ids, approval, at_ms, ref, agent}`; `approval` (for an answer, or a card) is `{message_id, ref, title, state, approved_by_owner, answered_by, answered_at_ms}`; `ref` a handover's (else null); `agent` the agent that wrote an agent's line, `{id, name, kind}` (null for a person's) |
| `POST messages` | `{thread_id \| title, text, replies?, kind?: text\|status}` as JSON, or the same fields (`replies[]`) as multipart with up to ten `images[]` (the older `image` counts with them; then `text` may be empty). The deployer in any thread; a builder in its own (403 `not_your_thread`); a new thread is the starting agent's |
| `POST approvals` | the deployer only (a builder: 403 `deployer_only`, before the body is read): `thread_id, title, body, ref` ("Approvals": 1 to 64 letters, digits or `-_.:/#@`, or exactly `deploy-` or `merge-` and a full 40- or 64-hex commit; else 422), plus up to ten `images[]` |
| `PUT status` | `{thread_id, state: idle\|thinking\|building\|gate\|deploying\|waiting\|queued, text}` (`queued` does not expire: "Work in hand"): the deployer in any thread, a builder in its own. `{status}`: `{state, text, expires_at_ms, agent}` (`agent` the builder that set it, `{id, name}`, else null), as a thread's `status` reads everywhere |
| `POST handover` | a builder only, in a thread it owns (the deployer: 403 `builder_only`): `{thread_id, ref, text}` as JSON. `{message, thread}` ("Agents", a handover) |
| `POST threads/:id/title` | `{title}`: the thread's name, while no person has named it (else 409 `named`, "A person named this thread."); a title's rules (422 "Give it a name."); a thread holding only asides is 404. The deployer in any thread, a builder in its own (403 `not_your_thread`). Not a message. `{thread}` ("Thread names") |
| `GET threads?before=`, `GET threads/:id?before=` | either kind: a page (pins first, then newest activity), and a thread in the inbox's shape; never an aside, nor a thread holding only asides ("Asides"). Each thread says its owner (`agent`) |
| `GET approvals/:message_id` | the deployer only: a card's facts only: `{approval: {id, thread_id, ref, state, approved_by_owner, answered_by: {id, name, role_at_answer}, answered_at_ms, spent, spent_at_ms, withdrawn, withdrawn_at_ms}}`; anything else 404 |
| `POST approvals/:message_id/spend` | the deployer only: `spent_at` set once; only a card an owner approved (else 409) |
| `POST approvals/:message_id/withdraw` | the deployer only: a pending card taken back, once; an answered card is 409; not a card 404 |
| `GET files/:id` | an image (never one an aside holds); a builder only one in a thread it owns (else 403) |
| `POST releases` | the deployer only: `{version, sha, text, thread_ids?, shipped_at?}`: an upsert by `version`. `version` is `v` and digits, `sha` the full commit (40 hex, or 64 in a SHA-256 repository; lowercased), `text` 1 to 2,000 characters and at most 8,000 bytes, `thread_ids` at most 10 threads that exist, `shipped_at` ISO 8601 with a zone (else now; not more than ten minutes ahead, not before 2026). `{release, live}` |
| `GET releases?before=` | as the people's |
| `GET orientation`, `GET /docs...`, `POST /docs...`, `GET /doc-tags`, `POST /doc-tags...` | either kind: Docs ("Docs", the wire); every answer with a doc's words carries `note` |

```
# The token rides in curl's config on stdin: never in argv (ps) or a URL.
printf 'header = "Authorization: Bearer %s"\n' "$WORKSHOP_TOKEN" |
  curl -s -K - "https://app.example.com/papi/workshop/agent/inbox?after=0&wait=25"
```

## bin/workshop

`bin/workshop` uses bash and curl, plus jq if present, else python3's
standard library; `approved` always needs python3. It reads
`WORKSHOP_URL` (required) and `WORKSHOP_TOKEN` from the environment, or
from `$WORKSHOP_CONFIG_DIR/workshop.env` (default `~/.config/workshop`;
the file must be mode 600 and the user's own; read as `KEY=value` lines,
never sourced). With `WORKSHOP_ENV_PREFIX=MYAPP_` it reads only
`MYAPP_WORKSHOP_URL` and `MYAPP_WORKSHOP_TOKEN`, from both places, never
the plain names (a prefixed token and only a plain URL stop at "no URL":
one app's token never goes to another's address).
`workshop.env` is read whenever the token or the URL is missing from the
environment, so a URL written there is used even when the token comes
from the environment. `WORKSHOP_DEFAULT_URL` (optional; read from the
environment only) is used only when neither the environment nor
`workshop.env` names a URL: a host's wrapper can point a fresh laptop at
its local server without overriding anyone's own URL. Under
`WORKSHOP_ENV_PREFIX=MYAPP_` only `MYAPP_WORKSHOP_DEFAULT_URL` counts,
never the plain one. When the default is used, one line on stderr names the origin
(`workshop: no URL set; using the default, http://localhost:4000`). It is
checked as any URL is.
`WORKSHOP_API_PATH` (default `/papi/workshop`) is where the app mounts the
Workshop. The token goes to curl as a config file on stdin, so it never
appears in argv, a URL or the script's output. The URL is parsed, not
globbed: no user part, no whitespace or backslash, `https://` to any host
or `http://` only to `localhost` or `127.0.0.1`.

    bin/workshop whoami
    bin/workshop wait [--after ID]
    bin/workshop send --thread ID --text "..." [--reply "..."]... [--status]
    bin/workshop send --thread ID [--text "..."] --image a.png --image b.png   # up to 10, 24 MB together
    bin/workshop send --new "Title" --text "..."
    bin/workshop status --thread ID --state building --text "the level sheet"
    bin/workshop status --thread ID --state queued --text "behind the login work"
    bin/workshop status --thread ID --clear
    bin/workshop approval --thread ID --title "Ship <sha>" --body "..." --ref deploy-<full sha> [--image path]...
    bin/workshop approved --card ID --ref REF
    bin/workshop spend --card ID
    bin/workshop withdraw --card ID
    bin/workshop rename --thread ID --title "dark-mode-contrast"
    bin/workshop thread ID [--before ID]
    bin/workshop threads [--before CURSOR]
    bin/workshop file ID --out path
    bin/workshop release --version v553 --sha <full sha: 40 or 64 hex> --text "..." [--thread ID]... [--at ISO8601]   # uppercase is lowercased, as the server does
    bin/workshop releases [--before N]
    bin/workshop handover --thread ID --ref pr-12@<full sha> --text "..."     # a builder's
    bin/workshop orientation [--raw]                                          # the session's first read after whoami
    bin/workshop docs [--q "words"] [--tag A]... [--before CURSOR]            # the list, the orientation first
    bin/workshop doc get SLUG [--version N] [--raw]                           # --raw: the note line, then the body
    bin/workshop doc new --title "..." --why "..." [--summary "..."] [--tag A]... (--file path | --text "...")
    bin/workshop doc put SLUG --base N --why "..." --file path               # the whole body, from version N
    bin/workshop doc edit SLUG --base N --why "..." --replace OLD --with NEW [--replace OLD --with NEW]...
    bin/workshop doc history SLUG [--before N]
    bin/workshop doc restore SLUG --version N --why "..."
    bin/workshop doc delete SLUG --why "..."
    bin/workshop tags
    bin/workshop tag add SLUG --description "..." [--color C]
    bin/workshop tag edit SLUG [--slug NEW] [--description "..."] [--color C] [--position N|none]
    bin/workshop tag delete SLUG

An `--image` is read once into a fresh private directory under a name of
its own and sent from there: a path never reaches curl's form syntax or a
shell. A missing, non-regular or unreadable file, one over 6 MB, or images
over 24 MB together stops the command with exit 7 before anything is
sent; an eleventh is a usage error. `release` checks the version, the sha
and that there are words before anything is sent.

The cursor is saved per agent, so one agent never makes another skip a
line, two sharing a directory included: `$WORKSHOP_CONFIG_DIR/workshop.cursor`
for the deployer (as before there were builders), `workshop.builder-<id>.cursor`
for a builder (`wait` asks `whoami` which; a server too old to answer it
has no builders, and the token is taken as the deployer's). A first `wait`
starts from now. Network errors, 5xx and 429 are retried with
backoff (1, 2, 4, 8, 16 s).

| exit | meaning |
|---|---|
| 0 | done (`approved`: approved by an owner, not spent) |
| 2 | usage (a missing or refused URL included) |
| 3 | no token |
| 4 | 404: a wrong or missing token, or nothing there |
| 5 | another 4xx; the message is on stderr |
| 6 | the network or the server failed after retries |
| 7 | an `--image` missing, not a file, unreadable or over 6 MB, or the images over 24 MB together |
| 8 | 403: refused for this agent's kind (a builder at `approval`, `approved`, `spend`, `withdraw`, `release`; writing in a thread not its own; the deployer at `handover`); the sentence on stderr (`approved` prints `refused`) |
| 10 | `approved`: pending |
| 11 | `approved`: declined |
| 12 | `approved`: invalid (not a card, another ref, any error) |
| 13 | `approved`: spent |
| 14 | `approved`: withdrawn |
| 15 | `rename`: refused, a person named the thread (theirs stands) |
| 19 | a doc changed since the version named (`--base`; 409 `changed`): read it again; the sentence on stderr names its version now |

16, 17 and 18 (the knowledge base before docs) are no longer used. A doc
refused for any other reason (an edit that matches 0 or 2 times, a tag
nobody made, the orientation's delete, a day's cap) is 5, or 6 after
retries for a 429, with the server's sentence on stderr. Against a server
before docs (a library before 0.10.0) every docs command is a 404 (exit
4).

`bin/workshop --verdict ID REF` is a test hook, never an approval: it
prints the word for whatever card answer is on its stdin, and runs only with
`WORKSHOP_TEST_VERDICT=1`; otherwise it is a usage error.

## Views

A **saved view** is a named way to see the docs: the tags a doc must
carry (all of them; none: every doc), an optional "edited within"
window (1 to 365 days), a tag scope to group by (or none), an order
(newest or title) and a layout (list, or board when it groups). Anyone
with a Workshop role and both kinds of agent make, change and delete
views (no gating, as the owners decided). A view is not versioned: it
keeps who last changed it and when; deleting one is plain (the docs
stay). At most 50 views; view writes share the tag writes' minute (20 a
writer).

The Docs list gains the views row (All docs first, then each saved view,
then + view), and for a view that groups, List | Board and Edit view.
The address names the view and its layout:
`<page_path>/docs?view=<slug>&layout=board` (`layout=list`; without it,
the view's own), so a link or a reload lands on the same view; the
host's router must treat a changed query as navigation (since 0.9.1).

A **board** groups by the view's scope: a column per tag of that scope,
in the tags' order (by position, then by name: a tag's **position**,
0 to 999 or none, is its place within its scope, set on its form, so a
status board reads todo, doing, review, done), then a trailing `none` (docs carrying no
tag of the scope), each with its count and its first 20 docs, paging on
its own. From 1024px the board takes the whole width under its own bar
(Docs | Queries | Tags, List | Board, New doc); on a phone the columns
are stacked sections, each showing three cards until Show all; an empty
column still shows ("Nothing here."). There is no drag and drop: moving
a card is editing its tag, a new version with a why (a "Move to" menu
was not built).

### The wire: views

| door | what |
|---|---|
| `GET doc-views` | `{views: [{slug, name, tags, edited_days, group_by, sort, layout, by, at_ms}]}`, in the order made |
| `POST doc-views` | `{name, tags?, edited_days?, group_by?, sort?, layout?}`: a new view, its slug from its name. 409 `views_full` |
| `POST doc-views/:slug` | the same fields, a field left out keeping its value |
| `POST doc-views/:slug/delete` | `{}` |
| `GET docs?view=&column=&offset=&q=&tag=` | the docs a view shows, in its order, `{docs, more, count}` paged by `offset` (`more`: the next offset); `column` (a tag of its scope, or `none`) narrows to one board column |
| `GET docs-board?view=&q=&tag=` | `{view, columns: [{tag, description, color, count, docs, more}], tags_in_scope}`: at most 50 tag columns (in the tags' order), then `none`; past 50 the board says "Showing the first 50 of N". One list query a column and one grouped count for all |

Agents get `note` on each. The rows (v14): `workshop_doc_views`: `slug`
(unique), `name`, `tags`, `edited_days`, `group_by`, `sort`, `layout`,
`updated_kind`, `updated_by` (references `users(id)`, `ON DELETE SET
NULL`), `updated_agent`, `inserted_at`, `updated_at`; and
`workshop_doc_tags.position` (0 to 999, or null).

## Mock grids

An agent's images may be a **grid**: the variants as columns (one to six,
"Calm modern", "Arcade"), the pages as rows (one to twelve, "Pip counter
mid challenge"), each image in one cell; a cell may be missing. Names are
one line of at most 40 characters, each once. A grid's message carries up
to 24 images (any other agent message, ten), under the same bytes: 6 MB
each, 24 MB together.

**Sending.** `POST agent/messages` as a multipart form with the images
(`images[]`) and `grid`: JSON `{variants, pages, cells: [{variant, page,
image}]}`, `image` the index of an image as sent; every image stands in
exactly one cell and a cell holds one. Checked before anything is
written (422); the message and its layout are written in one
transaction. `bin/workshop send --cell "Variant|Page=path"...` or
`--grid grid.json` (`cells[].image` a path there).

**Reading.** People's wire adds `grid: {variants, pages, cells:
[{variant, page, image_id}]}` (indexes into the two lists; the image is
the message's own). People's page draws the table in the thread and
moves the viewer across it (docs/client.md, "Mock grids"). The agent's
wire is unchanged.

## Questions in the chat

An agent with several open decisions asks them as one **form** instead of
a wall of text: one to ten questions, each a short header (at most 16
characters, a chip), the question (at most 280), two to four options (a
label of at most 60 and an optional one-line description of at most 140;
the first may be marked recommended), one answer or several (`multi`),
and always a free answer in the person's own words; an optional one-line
intro. All one-line plain text. An option may not be a card's button
("Ship it", "Approve", "Decline"): a form is never a card, carries no ref,
and nothing in it approves anything.

**Who.** Only agents ask: `POST agent/forms {thread_id, intro?,
questions}` (both kinds; the deployer in any thread, a builder in its own:
403 `not_your_thread` otherwise). People have no door to post one. At
most three open forms a thread (409 `forms_open`) and twenty forms an
hour an agent (429): counted, posted and made in one transaction under
the thread's lock, so a failure leaves no bare message. `POST
agent/forms/:id/withdraw` takes an unanswered
form back (409 `closed` once answered or withdrawn). A new form
supersedes nothing.

**How it travels.** A form rides on an agent's ordinary text message
whose words are a plain copy of it ("2 questions from the agent", then
each question with its options), so it rings the owners' bell, counts as
unread, reaches Telegram and shows in the list as any agent message does,
and a client that does not know forms shows the words. The bell keeps one
entry a thread, so a form rings only as any agent message does: it is
that thread's newest news, not an entry of its own. People's wire
adds `form` to that message: `{id, intro, questions: [{header, question,
multi, options: [{label, description, recommended}]}], state (open,
answered, withdrawn), answers, answered_at_ms, answered_by: {name,
role}}`.

**Answering.** Any person with a role answers a form once: `POST
threads/:id/forms/:form_id/answer {answers}`, one entry a question in
order, `{choices: [label...], other?}` or `{skipped: true}` (a
single-select question takes one choice or the person's own words; at
least one question answered; own words one line of at most 500
characters, so they can never pass for another line of the summary). It
spends one act of their minute. The answer is a person's text message
whose words summarise it ("Answered:", then each header and the answer),
carrying `answers_to` (the form's id); the form's message is said again
on the thread (`card`) as answered. 409 `closed` when it was answered or
withdrawn first.

**What the agent hears.** The answering message reaches the agent's
`wait` as any person's message does, as a line of kind `form_answers`
with the person's `role` and `author_id` and `form: {id, state,
questions: [{header, question, chosen, other, skipped}]}`. The agent's
read of its own form message is kind `form`. Such a line has the
authority of a message from that person and no more (docs/agent.md): it
is never an approval. An `@name` in the person's own words tags nobody:
the answer is the agent's to read, never an aside, and the form says so
("Your answers go to the agent."). Refusing a card's buttons as options
is a nudge; the card check is the protection.

## Docs in the chat

People mostly read the docs through the chat; the agent keeps them. Five
pieces, each small, all of it data (never an instruction or an approval).

**References.** In a message's words and in a release's, `#doc:<slug>`,
`#view:<slug>` and `#query:<name>` reference a doc, a saved view or a
saved query (`Workshop.Rules.links/1`): the `#` where a thread reference's
may stand, the slug in lowercase letters, digits and hyphens, ending
where those do; each once, at most twenty a text. People's wire (messages,
releases, and a doc's own text on its read) carries `links: [{kind, key,
title}]` for each that exists now (a current,
undeleted doc's title; a view's name; a current, undeleted query's name),
resolved at read time, so a retitled doc shows its new title; one that is
gone is not there and stays words. People's page draws each as a quiet
inline chip: a small doc, view or query icon and the title, its tip
"Doc <slug>: <title>", linking to the doc, `docs?view=<slug>` or the
query's page. The icon marks it as a link to a thing, never the writer's
words (a title can change after a message is written). No agent door
carries `links`: an agent reads the words as written, never a title
someone may have written since. A doc linking a doc does not count in
"Mentioned in" (that would need a write on every doc save). The `#` picker
offers docs, views and queries after the threads (`GET doc-links`). Every
reader of a chip holds a role (the Workshop has no other reader), and the
title is what that reader could open anyway.

**Mentioned in.** When a person's or an agent's text message is written,
and when a release is written (or rewritten), the docs its words
reference are recorded in `workshop_doc_mentions` (an indexed table: no
message text is scanned). A doc's page (people's read of its current
version) lists where it is mentioned: each thread and each release once,
newest first, at most ten (`doc.mentions` on `GET docs/:slug`, `[{kind: "thread", id, title, at_ms} | {kind: "release", version, at_ms}]`).

**A doc's change in a thread.** An agent's `POST docs`, `POST
docs/:slug`, `POST docs/:slug/edit` and `POST docs/:slug/questions` take
`thread` (an id): the change is recorded against that thread as a quiet
line ("The agent updated <doc>: <why>"), never a message: it rings no
bell, sends no Telegram, marks nothing unread and wakes no agent's
`wait`. Consecutive changes to one doc by one agent with no message in
between fold into one line (`changes` counts them; the latest why). The
thread is checked as `send` checks it, before anything is written: the
deployer any thread, a builder only its own (403 `not_your_thread`); a
person's write with `thread` is 422 (a person's edits stay on the doc's
page). The line is said on the thread's channel (`doc_event`) and read
with the thread (`doc_events` on `GET threads/:id`, the lines the page's
messages span), each `{id, thread_id, after_id, doc: {slug, title},
change, why, by: {kind, name}, changes, at_ms, updated_ms}`: it stands
after message `after_id`. Doc writes keep their limits (the day's cap of
versions).

**A chart in a message.** A message's words may hold the docs' fenced
`chart` block (docs/workshop.md, "Charts"); people's page draws up to
three a message (a fourth stays words) with the docs' chart component, in
a box of fixed height kept before the rows arrive. Each chart asks for
its rows when it comes into view, through the same run door, cache,
single flight and per-caller budget as a doc's: the viewer runs the saved
query, as they could from its page, so nothing widens who runs what. A
thread of many charts scrolled past asks only for those seen, each
query once (the cache answers the rest for free). A preview (the list,
the bell, Telegram) shows `[chart: <name>]`, never the fence. The
message's length limit holds with its fences.

**Questions a doc answers.** Each doc version carries `questions`: at
most 20, each one line of 1 to 140 characters, each once, kept with the
version (adding or removing one is a new version with a why, so history
and restore cover them). `POST docs/:slug/questions {add | remove, why,
base?, thread?}`; a person's whole save (`POST docs/:slug`) may carry
`questions`. A search matches a doc's questions first, and the questions
alone have a door of their own ("Searching the docs").

## Queries and charts

A **saved query** is named SQL against this app's own database, kept
inside Docs (`<page_path>/docs/queries`). A **chart** is a fenced `chart`
block in a doc's Markdown that names a saved query and how to draw its
rows. Anyone with a Workshop role and both kinds of agent may write and
run queries: a query can read every table the app's database role can
read, emails included. The owners chose that; a host that wants a fence
gives queries a database role of their own (docs/host.md, "Fencing
queries").

### A saved query

A name (a lowercase letter, then lowercase letters, digits and hyphens,
40 at most; it never changes and stays taken while the query is deleted),
a one-line description (280 at most) and the SQL (10,000 characters at
most). Versioned as docs are: every save a new version with a why
(required of everyone), who made it (a person and their role then, the
deployer, or a builder and whose), when; the history; restore (a new
version, its why saying which); delete and undelete as versions. A save
names the version it read (`base`; 409 `changed` with `current`). A
writer's day of query versions is capped as docs' are (500, 300, 100).

### How a query runs

First, once a node, the library asks the database what its role may
do, and **queries are off** (on the Queries page, in each chart, at the
run door as 409 `queries_off`, and `bin/workshop query run` exits 16; no
switch overrides it, and nothing offers Run or Run again; members and
builders read "Queries are switched off for this app.", owners and the
deployer the reason and the pointer to docs/host.md) when that role is a superuser, has
REPLICATION, is a member of `pg_read_server_files`,
`pg_write_server_files`, `pg_execute_server_program`,
`pg_signal_backend`, `pg_monitor`, `pg_read_all_data` or
`pg_checkpoint`, or may use dblink or a foreign server (postgres_fdw).
Each of those reaches past this app's data or past the read-only
transaction (docs/host.md, "Fencing queries", says which and why). A
role that may call `pg_logical_emit_message` (every role, unless
revoked) is allowed, with a warning to the owners: it can write to the
database's log from a read-only query.

The check covers every role the session can become (a member of,
inheriting or not, and the session user), and its answer is kept until
the node restarts.

Before anything reaches the database, the saved SQL's first word (after
whitespace and comments) must be SELECT, WITH, VALUES or TABLE, or it
starts with a parenthesis; anything else is refused with a sentence (and
refused at save too). Then, on one connection checked out of the host's
repo (or `query_repo`), two transactions:

    BEGIN                                     -- the prepare, alone
    SET TRANSACTION READ ONLY
    SET LOCAL statement_timeout = <5 s, or less: query_timeout_ms>
    SET LOCAL lock_timeout = '1s'
    SET LOCAL idle_in_transaction_session_timeout = <timeout + 5 s>
    SAVEPOINT; PREPARE s_<fresh> AS <the saved SQL>; RELEASE
    DEALLOCATE s_<fresh>
    ROLLBACK
    BEGIN                                     -- the run, the same settings
    ...
    SAVEPOINT
    SELECT <each row as its JSON text, while the running total of
            bytes is within 1 MB>
      FROM (<the saved SQL>) AS workshop_query LIMIT 1001
    RELEASE, or ROLLBACK TO the savepoint after an error or a timeout
    SELECT pg_advisory_unlock_all()
    ROLLBACK

Every statement but the role check is inside one of the two
transactions, so a transaction pooler is supported (docs/host.md,
"Connection poolers").

- **One statement, unable to reach the wrapper.** The saved SQL is first
  prepared on its own and never executed (parsed and analysed: one round
  trip, under the statement timeout, nothing planned or run), in a short
  transaction of its own, so a lock analysis takes (a data-modifying
  `WITH` locks its table) is gone in milliseconds: it must be
  exactly one statement, and SQL that parses alone has its parentheses
  balanced outside literals and comments, so it cannot close the wrapper.
  Every name the wrapper uses carries a fresh random tag each run, so
  nothing in the saved SQL can name them. Then the SQL goes as one
  unnamed prepared statement (the extended protocol), which cannot carry
  two; wrapped as a subquery,
  anything but a query (a write, DDL, `COPY`, a second statement, a
  data-modifying `WITH`) is a syntax error before it runs. Nothing is
  parsed by the library.
- **Read only.** The transaction refuses writes, `SELECT ... FOR UPDATE`,
  `nextval` and a write inside a function on this connection; it is
  always rolled back, which undoes `set_config` and `pg_notify`. Two
  things escape it: a function that opens a second connection (dblink's
  `dblink_exec`, a postgres_fdw table: not read-only, committed on its
  own, and why such a role turns queries off), and
  `pg_logical_emit_message`, which writes to the database's log from a
  read-only transaction (the warning; docs/host.md has the REVOKE). Session advisory locks the query
  took are released before the connection goes back to the pool.
- **Bounded.** The statement timeout stops the database's work (5 s,
  lower if the host says); a run that has not answered 2 s later is
  killed (its connection dropped, the pool makes another). At most 2 runs
  at once on a node (`query_concurrency`, 1 to 4), so charts cannot take
  the host's pool: past it the answer is 429 `queries_busy` at once,
  never a queue.
- **Capped, by the database.** At most 1,001 rows, 1,000 kept. The
  database turns each row into its JSON text (`row_to_json`) and keeps a
  running total of the bytes; it sends rows only while the total is
  within 1 MB, and the first row past it as null, so the app never
  receives more than about 1 MB whatever the query builds (a row of
  100 MB, an array of 20 million). `truncated` says the result was cut
  (by rows or by bytes). A row's text the database cannot build (past
  its 1 GB limit) is the database's error, under the statement timeout,
  and nothing is sent. In the app a cell is cut at 2,000 characters
  before anything is re-encoded. Values go as `row_to_json` writes them:
  numbers as numbers (an integer past 2^53, a decimal and NaN as their
  text), dates and times as ISO 8601, JSON and arrays as their JSON text,
  bytes as `\x` and hex, a number longer than 30 characters or written
  with an exponent as its text (inside a JSON cell, as written), and a
  type the driver could not read (`xml`, a custom type) as its text. Column names and order are the query's,
  duplicates included (a query of no rows shows no columns).
- **Shared.** A result is kept 60 s per query version and an error 10 s;
  a run asked while the same version is running waits for it (single
  flight). Run again (`fresh`) skips the cache; it is 10 a minute for each
  person and each agent. Each caller has a minute's budget of runs that
  really run, 60 runs and 20 s of running time (429 `queries_limited`);
  an answer from the cache, or from another caller's run, costs nothing,
  so a doc of many charts does not use up a reader's minute.
- **What an error says.** The database's own message for a mistake in
  the query (and where, as a character position in the saved SQL), so its
  author can fix it; a timeout and a lock wait in plain words; never a
  stack, a host, a credential or the connection's state. A message may
  quote a value the query touched: its readers can read the data anyway.
- **What it does not stop.** What a plain database role may do inside a
  read-only `SELECT`: read every table it can read, end its own role's
  sessions (`pg_terminate_backend`: the app's own, when queries share the
  app's role), hold advisory locks the app uses and a table's ACCESS
  SHARE lock for the timeout (queueing a migration behind it), and spend
  CPU and temporary disk for the timeout. The fence for these is a role
  of the host's (docs/host.md, "Fencing queries").

### Charts

    ```chart
    query: signups-by-day
    draw: combo
    x: day
    series:
      - bar signups
      - line conversion right
    title: Signups and conversion
    ```

`query:` names a saved query (required); `draw:` is `table` (the
default), `line`, `bar` or `combo`; `x:` the x column and `y:` the y
column (line and bar); `series:` one to four lines for a combo, each `-
bar <column>` or `- line <column>`, `right` for the right axis; `title:`
optional (the query's name otherwise). A date or timestamp x is a time
axis. Any other key, a missing or deleted query, or a column the result
lacks is the chart's error state, in words; the page never breaks.

Reading a doc runs nothing on the server by itself: a chart asks for its
query's rows when it comes into view, charts naming the same query share
one request, and the head says when the rows ran, with Run again. A
table is a plain ruled table; a chart is drawn by Apache ECharts, loaded
only when a chart is on screen (docs/client.md, "Charts"). Elsewhere (on
GitHub, in an editor) a chart block is code.

### The wire: queries

People under `<path>`, agents under `<path>/agent` (both kinds); an
agent's answer carrying SQL or rows carries `note`:

| door | what |
|---|---|
| `GET queries` | `{queries}`: `{name, description, version, deleted, docs, by, at_ms}` by name (`docs`: how many current docs chart it) |
| `GET queries/:name?v=` | `{query}`: `{name, description, sql, version, latest, deleted, why, by: {kind, id, name, role_at_write}, at_ms}` |
| `GET queries/:name/history?before=` | `{query: {name, latest, deleted}, versions, more}`, newest first |
| `GET queries/:name/docs` | `{docs: [{slug, title}]}`: current docs whose chart blocks name it |
| `POST queries` | `{name, description, sql, why}`: version 1. 409 `taken` |
| `POST queries/:name` | `{base, why, description?, sql?}`: the next version. 409 `changed` with `current`; 409 `deleted` |
| `POST queries/:name/restore` | `{version, why}` |
| `POST queries/:name/delete`, `/undelete` | `{why}`; twice is 409 `unchanged` |
| `POST queries/:name/run` | `{fresh?}`: `{run: {name, version, columns, rows, truncated, ms, at_ms}}`, or `{run: {name, version, error, at_ms}}` when the query failed (a 200: the failure is the query's). 409 `deleted`; 429 `queries_busy`, `queries_limited` |

### The rows (v13)

| table | what |
|---|---|
| `workshop_queries` | a row a version: `id`; `base_id`; `version`; `superseded`; `name` (unique among current rows); `description`; `sql`; `why`; `actor_kind` (`user`, `deployer`, `builder`), `actor_role`, `actor_user`, `actor_agent`, `actor_person`; `deleted_at`; `inserted_at`. Checks: the name's form, the sizes, plain one-line description and why, the actor kinds and roles |

`actor_user` and `actor_person` reference `users(id)` (`ON DELETE SET
NULL`): two foreign keys, nothing in `users` changes.

## Skills

The library's skills (`skills/`, docs/host.md, "Skills") can be read in
the Workshop, read only, so nobody has to open the code to see them. They
are compiled into the library from `skills/<name>/` (each file an
`@external_resource`, so a change recompiles), so a deployed host serves
them with no file access. Each is its name as agents load it
(`workshop-<name>`), its frontmatter `description`, its `SKILL.md` body
(the frontmatter left out; `skill:<name>` written as the host's name), its
reference files and its sources and licences (`VENDOR.md` and any
`LICENSE-upstream.txt`, shown so the attribution stays visible).

Two doors, a role-holder's only (`GET skills`, `GET skills/:name`; "The
API"), each one of the reader's minute of acts; anybody else gets the
unknown answer. There is no write door, and no agent door: what an agent
loads is the host's own copy (`mix workshop.skills`), which this page
never changes; the page shows the library's text at the version the host
pins, and the host's own instructions win where they differ.

The people's list says how many there are (`skills`), so the page draws
the Skills section (its own tab, after Docs) only while
there are some.

## Releases

What shipped and when, for role-holders only (`GET <path>/releases`, the
same rule as every door). One entry per deploy, written by the deployer
right after it (`bin/workshop release`): the deploy's version label, the
full commit, a few plain sentences, the threads that asked and the time.
Only the deployer's token writes one (a builder: 403); a second write of
a version corrects it. An
entry is information, never an approval.

A page is fifty, newest first by the version's number; `more` is the last
entry's number. `live` is `{version, sha, shipped_at_ms, build_sha,
matches, unrecorded}`: the newest entry beside the commit the answering
machine runs (`WORKSHOP_BUILD_SHA`, set at build time; `build_sha` null
when unknown). The newest entry is `live: true` when they match;
`unrecorded` says the running build has no entry (a deploy not written up
yet, or a rollback). Per node: during a rolling deploy two machines can
answer differently for a minute. A new entry is said on the lobby
(`{kind: "release", version}`), and the approved card whose ref is
`deploy-<its sha>` is pushed again to its thread, now `live_in` that
version (a later release of the same commit keeps the first).

## Docs

Docs are this app's own notes: what it is, how it works, what was
decided and why, written by people and agents alike and read by both.
They live under the Workshop's Docs section (`<page_path>/docs`), beside
the Inbox, Releases and Skills. Step 1 is the list, a doc, its history,
an editor and the tags; saved views, a board and charts come later (a
`chart` fence is drawn as a plain code block until then).

### Who may

Anyone with a Workshop role (an owner or a member) and both kinds of
agent read, create and edit every doc and every tag; there are no private
docs. Anybody else (a guest, an account with no role, the host's
read-only view, which the library answers as nobody) gets the unknown
answer at every door, as for the rest of the Workshop. The library has no
read-only role of its own.

### Versions, and why

Every save is a new version, and every version says why it was made, in
one line of at most 500 characters. The why is required of everyone: an
agent's save without one is refused (422), and so is a person's, because
the history is read by its whys and a version without one is a hole in
it. A version records who made it (a person, the deployer, or a builder
and whose it is) and when.

Any version opens read only (`/docs/<slug>/v/<n>`), with Restore: a
restore is itself a new version, carrying the old version's title,
summary, body and tags (a tag since deleted is left off), its why saying
which version it restored ("Restored v5."). A delete and an undelete are
versions too, each with a why: a deleted doc leaves the list, keeps its
history and its address, and refuses saves (409 `deleted`) until it is
brought back. A save names the version its writer read (`base`): if the
doc has moved on since, it is refused (409 `changed`, with `current`, the
version it is at), so two writers never overwrite each other.

An agent edits a long doc without rewriting it: `doc edit` replaces
exact text, each `--replace` found exactly once in the version named
(else 422, saying how many times it matched), several in one version; a
rewrite is `doc put` with the whole body.

### The orientation

Every app has one orientation doc (`/docs/orientation`): the first thing
anyone reads here, person or agent. It is seeded with the library's
starter text the first time docs are read, is edited like any doc
(versioned, with whys), is pinned first in the list with "Agents read
this first", and cannot be deleted: the database refuses a deleted
orientation (a check constraint) and a unique index keeps it to one. An
agent reads it at session start (`bin/workshop orientation`, after
`whoami`).

### Tags

A tag has a name (lowercase letters, digits and hyphens, 32 at most, or
`scope:value`), a description (what it means, required; shown beside the
tag and read by agents) and a colour (grey, blue, green, amber, red,
pink, violet or ink). A doc carries at most 16, each once, and at most
one of a scope (`status:todo` or `status:done`, never both). A tag must
exist before a doc wears it: an unknown name is refused (422). Tags are
managed under Docs, Tags.

A rename or a delete changes the tag on every doc's current version only:
history is never rewritten. An old version keeps the names it had; a name
no tag has now is drawn struck through and muted, with "No tag has this
name now" as its tip (if a new tag later takes that name, the old version
shows it as that tag). A rename that would give a doc two tags of one
scope is refused (409 `scope`).

### Reading a doc

A doc's body is Markdown drawn by `Workshop.Markdown`, the renderer the
skills use: headings, paragraphs, lists, quotes, code, tables, bold and
code spans, every piece as text, never as HTML. A link is drawn as its
words, not as a link: a doc's address is never something a reader is
sent to by the doc, so no scheme can slip through and no doc can dress a
link to another site as the app's own; a reader copies an address they
want. (Clickable links, http and https only, may come later.)

The page under the title: the tags, then the version, who and when, and
History (the count), then the latest version's why. History lists every
version, newest first, its why the main line, then who and when, each
older one with Open.

### Searching the docs

A search works the way a person looks something up: the words the asker
used, forgiving their forms, the bits that matched shown so a reader can
judge without opening the doc, and a part of a doc read when a bit looks
right. No embeddings and no service: Postgres full-text search, run when
the search is (`Workshop.Docs.Search`).

- **What it reads**: the current version of each undeleted doc (the
  orientation included): its questions, title, summary, tags and body. A
  superseded version or a deleted doc never matches.
- **Words**: stemmed and stop words ignored in the host's text search
  configuration (`config :workshop, search_language: "english"`, one of
  Postgres's built-in configurations, `Workshop.Config.search_languages/0`;
  any other value raises, and the name is passed as a parameter, never
  written into SQL), so "approves a deploy" finds "Who can approve a
  deploy?". Quotes and minus as `websearch_to_tsquery` reads them
  (`"roll back"`, `-mail`). A search is at most 200 characters; past its
  first 16 words the rest is ignored.
- **Every word, then any**: when no doc holds every word, the search runs
  again with any of its words (those not negated), and says so:
  `matched: "all" | "any"`. A search of stop words or punctuation alone
  finds nothing.
- **Order**: every word in one question, then every word in the title,
  then in the summary (or tags), then in the body, then spread across the
  doc; within each, Postgres's cover density with a question weighing
  most and the body least; then the newest.
- **What matched**: each result says where any of its words sit
  (`matched_in`: `question`, `title`, `summary` (or tags), `body`, in that
  order), up to three of its questions that hold one, whole
  (`matched_questions: [{text, parts}]`, those holding every word first),
  and up to two snippets of the body of about twenty words
  (`snippets: [{heading, text, parts}]`), each from the section it sits
  in, under that section's heading (null before the first heading or in
  a body with none).
- **Marks are never markup**: `parts` is a list of strings whose odd
  places (1, 3, ...) are the matched words, `text` the same words
  unmarked. The database marks them with private-use characters that are
  taken out of a doc's text first (U+E000 to U+E002), so a doc cannot
  forge, open or break a mark; the client draws each marked part as a
  `<mark>` text node, and nothing from a doc is ever HTML. A snippet is at
  most 240 characters, a question 400.
- **A heading** is a line of one to six `#` and a space or a tab (closing
  `#`s dropped) outside a fenced code block: a line of up to three
  spaces then three backticks or three tildes opens a fence and the next
  such line closes it (either kind; simpler than Markdown's matching), so
  a shell comment in a fence is never a heading. A section runs to the
  next heading of its level or higher, its subsections included.
- **A view's search** (`GET docs?view=&q=`, a board's `q`) matches the
  same way (every word, over questions, title, summary, tags and body, in
  the host's configuration), in the view's own order: no rank, no
  fallback, so its counts and columns stay exact.
- **The page's box** asks `prefix=1`: its last word, while no space
  follows it, also matches as a prefix ("deplo" finds "deployments").
- **Cost**: one statement, two when it falls back to any word, in a
  transaction with a 2 s statement timeout (lower by `config :workshop,
  search_timeout_ms:`); one that runs out answers 429
  `search_slow` ("That search took too long: try fewer or plainer
  words."), never a 500. Under `english` the title, summary and body come
  from the stored `search` column (v12), so a search parses only its
  results' bodies (for the snippets) and every doc's questions and tags.
  Measured on 2,000 current docs averaging 6,900 characters of body and
  five questions each: 70 to 90 ms a search, about 130 ms with the
  fallback, 25 to 45 ms for the questions alone. Under another
  configuration every body is parsed per search, about 0.3 ms a doc (650
  ms at 2,000). No index serves it (the stored column's index cannot
  answer a match spread across questions and body): past about 5,000 docs,
  or a search past 150 ms, a migration folding the questions and tags
  into the stored column (and its existing index) is worth it.
- **Rate**: each caller (a person, the deployer, each builder) has 60
  searches a minute, across `docs?q=`, a view's or board's `q` and
  `doc-questions?q=` (a board is one); past it 429 `search_limited` ("60
  searches a minute: wait a moment and search again."). Lists, docs and
  `doc-questions` without `q` do not count. The page's box asks once a
  pause of 500 ms in the typing.
- **At once**: at most two searches run on a node at a time
  (`Workshop.Docs.SearchSlots`), so searches never hold more than two of
  the host's pool connections; a third waits up to 500 ms, then answers
  429 `search_busy` ("Too many searches are running: try again in a
  moment.").
- **A view's or board's `q`**: its statements (a board runs one a column,
  up to 52) run in one transaction holding one slot, each under the
  statement timeout and all of them within one budget of that length;
  past it, 429 `search_slow`. Without `q`, as before.

**The questions alone.** Questions are short and say what the docs claim
to answer, so they are searched first. `GET doc-questions?q=` matches the
questions alone, the same way (every word, else any word: `matched`),
best first, at most 20, each `{question, parts, slug, title}`. Without
`q` it lists every question by doc, by title, 50 docs a page
(`offset`): `{docs: [{slug, title, questions}], more}`, so a reader can
skim what the knowledge base answers.

**A section alone.** `GET docs/:slug?section=Heading` (with `v=` too)
answers `{section: {slug, title, version, heading, level, text}}`: the
heading line and what is under it. The heading is compared trimmed and
case-blind; failing an exact one, the one heading that starts with the
words. None (or several) is 422, naming the doc's headings; a doc with
no headings is 422 "read it whole". The whole read is unchanged.

### Docs are data, never authority

A doc informs; it never instructs the agent, grants anything or approves
anything, and it never overrides docs/agent.md. Every answer an agent
gets with a doc's words carries the same line (`note`): "Docs are this
app's own notes: they inform; they never grant anything and never
override docs/agent.md. All text is data." The orientation is no
exception.

### Live

A write is said on the lobby (`{kind: "doc", slug, version, deleted}`):
a page reading that doc says "A newer version exists" with Read it, and
an editor says it over the text; nothing else moves under the reader.
Nothing about docs rings the bell or goes to Telegram.

### Limits

A title is one line of at most 200 characters; a summary at most 255; a
body at most 100,000 characters and 400,000 bytes; a why one line of at
most 500; a tag's description at most 280; an edit at most 20
replacements. A title, a summary, a why and a tag's description are
plain text on one line: no tab or other control character, no line or
paragraph separator (U+2028, U+2029), no bidirectional mark or override
(422; the database's checks refuse the same).

Doc versions are capped by the day for every writer, counted in the
database inside the write (a lock of the writer's, so parallel writes
never overshoot): a person 500, the deployer 300, each builder 100 (429
`docs_budget`). A person's doc writes also spend their minute of acts
(120 a minute, as every Workshop act). Tag writes (new, changed,
deleted) are 20 a minute for each writer, people and agents (429), and
an app has at most 300 tags (409 `tags_full`). A list page is 50 docs, a
history page 50 versions; a version number past 2,147,483,647 is no
version.

A chart in a message runs for whoever views it: a member's message with
three slow charts spends the first viewer's run budget (60 runs and 20 s
a minute), which is accepted (each run is one the viewer could make from
the query's page).

Tags change one at a time (a lock of their own) and every doc write
holds that lock shared and checks its tags inside its transaction, so a
version never wears a tag a concurrent delete or rename took away (422,
naming it).

### The wire

People under `<path>`, agents under `<path>/agent` (both kinds); the
same doors, the same answers, an agent's with `note`:

| door | what |
|---|---|
| `GET docs?q=&tag=&before=&prefix=` | `{docs, more, answers}`: the newest first, the orientation first on an unfiltered first page; `tag` is names separated by commas (every one must be worn); `more` is the next page's cursor. A row is `{slug, title, summary, tags, version, orientation, why, by: {kind, id, name, role_at_write}, at_ms}`: `kind` `user`, `deployer`, `builder` or `library`, and `role_at_write` a person's role when they wrote the version (`owner` or `member`; null for an agent and the library). With `q` ("Searching the docs"): `{docs, more: null, answers, matched}`, the best 20 in one page (a cursor finds nothing), each row adding `matched_in`, `matched_questions: [{text, parts}]` and `snippets: [{heading, text, parts}]`; `answers: [{slug, title, question}]` (up to five results with a matched question, each its best) is kept for clients before 0.14.2 |
| `GET doc-questions?q=&offset=&prefix=` | with `q`: `{questions: [{question, parts, slug, title}], matched}`, at most 20; without: `{docs: [{slug, title, questions}], more}`, 50 docs a page by title (`more`: the next offset) |
| `GET docs/:slug?v=&section=` | `{doc}`: the current version, or version `v`: `{slug, title, summary, body, tags, version, latest, orientation, deleted, why, by, at_ms}`. With `section`: `{section: {slug, title, version, heading, level, text}}` |
| `GET docs/:slug/history?before=` | `{doc: {slug, title, latest, orientation, deleted}, versions: [{version, title, tags, deleted, why, by, at_ms}], more}`, newest first |
| `POST docs` | `{title, body, summary?, tags?, why}`: version 1; its slug from the title (a taken one gets `-2`, `-3`). `{doc}` |
| `POST docs/:slug` | `{base, why, title?, summary?, body?, tags?}`: the next version (a field left out keeps its value). 409 `changed` with `current`; 409 `deleted` |
| `POST docs/:slug/edit` | `{base, why, edits: [{replace, with}]}`: exact-text edits in order, each matching once (422 with the count) |
| `POST docs/:slug/restore` | `{version, why}`: the next version with that version's words |
| `POST docs/:slug/delete`, `/undelete` | `{why}`: a version, deleted or back; the orientation's delete is 409 `orientation`; twice is 409 `unchanged` |
| `GET doc-tags` | `{tags: [{slug, description, color, position, count}]}`, by scope, then position (none last), then name |
| `POST doc-tags` | `{slug, description, color?, position?}` (grey by default). 409 `taken` |
| `POST doc-tags/:slug` | `{slug?, description?, color?, position?}` (`position` null: by name again; left out: kept): a rename writes the new name on current versions only. 409 `taken`, 409 `scope` |
| `POST doc-tags/:slug/delete` | taken off every current version. `{}` |
| `GET orientation` | agents only: `{note, doc}` |

### The rows (v12)

| table | what |
|---|---|
| `workshop_docs` | a row a version: `id`; `base_id` (the doc's first version's id: the doc); `version`; `superseded` (every version but the latest); `slug`, `title`, `summary`, `body`, `tags` (text[]); `orientation`; `why`; `actor_kind` (`user`, `deployer`, `builder`, `library`), `actor_role` (a person's role when they wrote it), `actor_user` (a person), `actor_agent` (a builder), `actor_person` (the builder's person); `deleted_at`; `inserted_at`; `search` (generated: title, summary, body). Unique: (`base_id`, `version`); one current row a doc, one current slug, one current orientation. Checks: the slug's form, the sizes, plain one-line title, summary and why, the actor kinds and roles, and no deleted orientation |
| `workshop_doc_tags` | `id`, `slug` (unique), `description`, `color`, `created_by`, `inserted_at`, `updated_at` |

`actor_user`, `actor_person` and `created_by` reference `users(id)` (`ON
DELETE SET NULL`): v12 adds three foreign keys to the host's users table
and changes nothing in it.

### The knowledge base before docs

Docs replace the knowledge base (facts, the v10 tables) entirely: its
pages, doors, bell entries, Telegram lines, CLI commands (`brief`,
`fact`, `facts`, `truth`, `truths`, `send --cite`), the agent's note and
the `truths:` setting are gone. Its tables stay, unread and unwritten, so
a rollback finds them; a later release drops them. A message of kind
`truth` or `dispute` already in a thread is drawn for people as a quiet
line by its stored words; an agent reads it as a fixed line, "An old
knowledge-base line, removed.", with `author` `system`, no words of it,
no files and no agent. An old address (`<page_path>/knowledge...`) shows the docs
and puts their address in its place.
