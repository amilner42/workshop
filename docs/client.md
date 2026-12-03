# The client half

The Workshop's page as a library for any Elm `Browser.application`: the
Elm (`elm/src/Workshop/*.elm`), its JavaScript (`assets/js/*.js`) and its
CSS (`assets/css/workshop.css`). It talks to the server half's routes,
JSON and channels exactly as they are; the only things a host chooses are
where the API and the page live, and the token its requests carry.

The host app keeps everything that is its own: the URL and the navigation
key, its bar and menu, sign-in, who is reading, its unknown page, and its
tooltips. The library never imports a host module.

## What is here

| path | what |
|---|---|
| `elm/src/Workshop/Page.elm` | the page: `Model`, `Msg`, `init`, `open`, `update`, `view`, `subscriptions`, `leave`, `title`, `compose`, `withConfig` (a port module) |
| `elm/src/Workshop/Config.elm` | `Config` and `defaults`: what the host tells the page |
| `elm/src/Workshop/Route.elm` | `Route` (`Inbox`, `Thread id`, `Releases`, `MyAgent`, `Knowledge`, `Truth id`), `fromUrl`, `fromPath`, `toPath`, all under a base path |
| `elm/src/Workshop/Api.elm` | the people's API: decoders, encoders and requests |
| `elm/src/Workshop/Http.elm` | JSON get and post, the multipart send, the `{ok, error}` envelope, the one CSRF retry |
| `elm/src/Workshop/Releases.elm` | the releases: decoders, the request, the pane |
| `elm/src/Workshop/Truth.elm` | facts on the people's wire (a fact, a cite, a correction, a fact's story, a page of the list), their doors, and the thread's pieces: a born line, the cited row, the "always read" strip, a correction's header, "Wrong?" |
| `elm/src/Workshop/Knowledge.elm` | the Knowledge tab and one fact's page (`Model`, `Msg`, `init`, `show`, `refresh`, `update`, `view`), inside the page |
| `elm/src/Workshop/SkillsPane.elm`, `Markdown.elm` | the library's skills, read only (the list, a skill's page), and the small Markdown reading that draws a skill as text |
| `elm/src/Workshop/Text.elm` | a message's words as text: backticks mono, http(s) links, tags and thread references as chips, never HTML; the composer's guess at whom words tag, and what its picker offers for (`pickQuery`) |
| `elm/src/Workshop/Viewer.elm` | the image viewer's view and its rules |
| `elm/src/Workshop/Camera.elm` | the optional camera for the host's bar (a port module) |
| `elm/src/Workshop/Menu.elm` | what the host's menu row needs: the membership decoder and the unread dot |
| `elm/src/Workshop/Bell.elm` | the bell for the host's bar: the count, the panel, live (a port module) |
| `elm/src/Workshop/Icon.elm`, `Time.elm` | icons (drawn by the CSS) and time words |
| `elm/harness/Main.elm` | a minimal host: typechecks the library and is the embedding example |
| `elm/gallery/` | dev only, never a host's: every knowledge surface drawn from fixtures (`bin/gallery`; "The gallery") |
| `elm/tests/` | the Elm tests |
| `assets/js/workshop.js` | `installWorkshop`: the socket (the page's and the bell's, and the reader's `typing` up the thread's channel), the scroll, the keyboard; re-exports `installWorkshopCamera` |
| `assets/js/workshop_viewer.js` | the `<workshop-zoom>` element (zoom, pan, swipe) and the viewer's history entry |
| `assets/js/workshop_camera.js`, `workshop_camera_size.js` | the composer's paste and the camera's clipboard read |
| `assets/css/workshop.css` | every rule the page draws with, on semantic tokens |
| `assets/css/workshop-tokens-example.css` | every token it reads, light and dark: a starting set |
| `bin/check-client` | compile, test, format check, JS parse |

## Elm

Elm has no private packages and the page uses ports, so the host compiles
the source. Add the library's `elm/src` to the host's `elm.json`:

```json
"source-directories": [
    "src",
    "<where this repo lives>/elm/src"
]
```

The host's `elm.json` must have these packages (the versions the library
is built and tested with):

| package | version | |
|---|---|---|
| `elm/browser` | 1.0.2 | direct |
| `elm/core` | 1.0.5 | direct |
| `elm/file` | 1.0.5 | direct |
| `elm/html` | 1.0.1 | direct |
| `elm/http` | 2.0.0 | direct |
| `elm/json` | 1.1.4 | direct |
| `elm/time` | 1.0.0 | direct |
| `elm/url` | 1.0.0 | direct |
| `elm/bytes` | 1.0.8 | indirect |
| `elm/virtual-dom` | 1.0.5 | indirect |

(`elm-explorations/test` 2.2.0 to run this repo's tests.) No Elm module
here imports anything outside `Workshop.*` and these packages.

### The config

```elm
type alias Config =
    { csrf : String              -- the page's CSRF token (x-csrf-token)
    , csrfRefresh : Maybe String -- GET answering {"csrf": "..."}, asked once when a write is refused as forged
    , apiBase : String           -- "/papi/workshop"
    , pageBase : String          -- "/workshop"
    , ownerName : Maybe String   -- a member's "Waiting for <name>", given only while there is exactly one owner; Nothing: "Waiting for an owner"
    , agentSetup : { envFile : String, tokenName : String, command : String }
                                 -- what "My agent" says to do with a new token; the defaults are the library's names
    }

config =
    let d = Workshop.Config.defaults in
    { d | csrf = flags.csrf, csrfRefresh = Just "/papi/me" }
```

When the host learns a newer token (its own "who am I" read), it passes
the page a new config: `Page.withConfig config model`.

A card's foot: every owner sees Ship it and Not yet (the first tap answers
for all; the others see the stamp at once, through the channel's `card`
event); a member sees "Waiting for <ownerName>" or, without one, "Waiting
for an owner"; an answered card's stamp names who answered ("Approved by
<name>", "Held by <name>"). Approved is not shipped: a deploy's card
(`deploy` on the wire) reads "Shipping · approved by <name>" until a
release of its commit is recorded, then "Live in <version> · approved by
<name>", a link to the releases (`live_in`, pushed again on the `card`
event). The state leads; one line in every state: the stamp's words give
way to an ellipsis at the end (the name, the time) before the line wraps,
so the foot keeps its height whatever the words.

The CSRF retry is the reference's: a write answered 403 with error code
`csrf` asks `csrfRefresh` for the session's current token and sends the
write once more with it; with `csrfRefresh = Nothing` the refusal stands.

### Routes

```elm
Workshop.Route.fromUrl config.pageBase url   -- Maybe Route
Workshop.Route.toPath config.pageBase route  -- String
```

`<base>` is the Inbox, `<base>/t/<id>` a thread, `<base>/releases` the
releases (`?v=<version>`: one picked, the same page address), `<base>/agent` "My agent", `<base>/knowledge` the Knowledge tab
`<base>/knowledge/<id>` one fact (a positive number), `<base>/skills` the
library's skills and `<base>/skills/<name>` one skill (`workshop-` and
lowercase letters, digits and hyphens). Anything else under the base is
`Nothing`: the host's unknown page. A host serves its app shell at all
eight (docs/host.md).

**Some Workshop places differ only by their query** (from 0.8.0: one
release picked is `<page_path>/releases?v=<version>`). The host's own
router must treat a changed query as a navigation and hand the new URL to
the Workshop page (`Workshop.Route.fromUrl`, then `Workshop.Page.open`):
compare the whole route the URL gives, never only the path. The symptom
when it does not: a release row changes the address but opens nothing on
a narrow screen.

### The layout

One rule everywhere (from 0.8.0): **a section bar over everything says
where you are; under it, the list of that section; beside it (from
1024px) or instead of it (under 1024px) the one item picked.** Never an
empty column: with nothing picked the item's side says what goes there
and offers the section's action.

- **The section bar** (`nav.ws-sections`, the width of the page, under the
  host's bar): the sections as pills, Inbox (`#ws-tab-inbox`), Releases
  (`#ws-tab-releases`, the live version beside it as quiet text,
  `#ws-ver`), Knowledge (`#ws-tab-knowledge`, while facts are on) and
  Skills (`#ws-tab-skills`, while the server shows skills), a tablist;
  the current one filled. On a phone the pills tighten, and under 360px
  with all four sections the version leaves the bar (the Releases
  column's head says what is live); never a second row, never a bar that
  scrolls. The gear
  (`#ws-agent-open`) at its end; on "My agent" no section is selected and
  the gear is.
- **Inbox**: the list column's head holds "Show archived" (`#ws-archived`)
  and New thread (`#ws-new`, the section's one filled button, labelled);
  then the threads (`#ws-inbox`). The item side: the thread, the new
  thread's composer, or "Pick a thread, or start one." with a quieter New
  thread (`#ws-new-empty`).
- **Releases**: the list column's head says what is live (`#ws-rel-live`);
  then a row a release (`ws-rel-row-<version>`, a link: its version, LIVE,
  when, its first line; `li.ws-rel-entry` with `data-version`). The item
  side: the release picked in full (`#ws-rel-detail`: its words, the
  threads that asked, the commit), the newest when none is picked. A
  release's address is `<base>/releases?v=<version>` (the same page
  address, so a host serves nothing new); a deploy card's "Live in vNNN"
  links there.
- **Knowledge**: the list column's head says what the list is, then the
  facts (the search, the tags, the five lists, the rows; `#ws-knowledge`).
  The item side: the fact (`#ws-truth-page`) its address names, its row
  selected, or a sentence saying what facts are (`#ws-kn-pick`).
- **Skills**, its own section: the list column's head says what the list
  is, then the skills (`#ws-skills`); the item side the skill
  (`#ws-sk-page`), or what skills are (`#ws-sk-pick`).
- **My agent** has no list: it takes the whole width.
- **Under 1024px**, one at a time: the list, until an item is picked (a
  thread, a release, a fact, a skill, "My agent": `.ws.is-open`), then
  the item with a back arrow (`.ws-back`) to its list.
- **Emphasis**: one filled button a screen (New thread; a fact's Confirm
  for an owner while it is unconfirmed; a card's approve), the rest
  outlined or text; a list's repeated action (a row's Confirm) is a text
  button. Boxes only where they mean something: a message, a card awaiting
  a decision, code, an input, the selected row. A release and a skill sit
  on the surface at the reading measure, a skill set like a README.

### Embedding the page

The host's model holds a `Workshop.Page.Model` while the page is up:

| | |
|---|---|
| `init : Config -> Route -> ( Model, Cmd Msg )` | the first Workshop address |
| `open : Route -> Model -> ( Model, Cmd Msg )` | another Workshop address while the page is up (the list stays, the thread changes) |
| `update : Msg -> Model -> ( Model, Cmd Msg, Out )` | `Out` is `NoOut`, `Go path` (push it with the host's `Nav.Key`) or `NotFound` (show the host's unknown page and run `leave`) |
| `view : Model -> Html Msg` | the page, under the host's bar |
| `subscriptions : Model -> Sub Msg` | the port, a 30 s clock, the viewer's keys |
| `leave : Cmd msg` | the reader went to a non-Workshop page: the socket closes, the viewer's history entry is forgotten |
| `title : Model -> String` | "Workshop", the thread's title, "Releases", "Knowledge" or "Fact #<id>" |
| `compose : Camera.Shot -> Model -> ( Model, Cmd Msg )` | the camera's screenshot: the new thread's composer with it attached |
| `withConfig : Config -> Model -> Model` | a new token |

The page never navigates by itself: every move is an `Out`, and its tabs,
thread rows and release chips are plain links the host's
`onUrlRequest` pushes. `elm/harness/Main.elm` is a complete host in under
three hundred lines; the heart of it, abridged:

```elm
route url model =
    case Route.fromUrl model.config.pageBase url of
        Just at ->
            if model.membership == Nothing then
                -- not a role-holder: the host's own unknown page
                ( { model | page = Unknown }, leaveIfWorkshop model )

            else
                case model.page of
                    Workshop current -> Page.open at current |> wrap
                    _ -> Page.init model.config at |> wrap

        Nothing -> ...

update (WorkshopMsg m) model =
    case Page.update m pageModel of
        ( next, cmd, Page.NoOut ) -> ...
        ( next, cmd, Page.Go path ) -> ( ..., Cmd.batch [ Cmd.map WorkshopMsg cmd, Nav.pushUrl model.key path ] )
        ( _, cmd, Page.NotFound ) -> ( { model | page = Unknown }, Cmd.map WorkshopMsg (Cmd.batch [ cmd, Page.leave ]) )
```

**The unknown-page rule.** The Workshop exists only for a role-holder. A
host shows the page only when its own session says the reader holds a
role (and no operator is viewing another account); anyone else at a
Workshop address gets the host's ordinary unknown page, the same answer as
an address that names nothing. The server refuses every door with 404 for
anyone else anyway, and the page turns a 404 from the list or a thread
into `NotFound`. A 404 from the releases is not one: it is drawn as
"Couldn't load the releases." with Retry (an older server mid-deploy).

**Height.** The page fills the visual viewport under the host's chrome:
set `--workshop-offset` to the height of what the host draws above it.

### Skills

The library's skills, read only (`Workshop.SkillsPane`, docs/workshop.md,
"Skills"), at `<base>/skills` and `<base>/skills/<name>` (`name` as
agents load it, `workshop-<name>`). Skills is a section of its own
(`#ws-tab-skills`) whenever the list's `skills` is above 0, beside
Knowledge or without it ("The layout"). As with
Knowledge, nothing starts at a skills address until the list has
answered.

- **The list**: a search (`#ws-sk-q`, by name and description, on the
  page), then a row each (`ws-sk-row-<name>`, a link): its name and its
  description clamped to two lines, so every row is one height; a line
  saying the agents load the app's own copies.
- **A skill's page** (`#ws-sk-back` to the list): its name, its
  description, a line naming the library's version and saying the app's
  own copy is what agents load and the app's instructions win, its text,
  its reference files, and "Sources and licences" folded
  (`#ws-sk-sources-toggle`, `aria-expanded`).
- **The text** is drawn by `Workshop.Markdown`, written for this and
  tested: headings, paragraphs, lists, quotes, fenced code and inline code
  in the mono face, bold, tables as preformatted text. Everything is
  text: raw HTML stays words, and a link is its words and its address in
  brackets, never an anchor. A long code line scrolls inside its block.

### Knowledge

What people see of the knowledge base (docs/workshop.md, "Facts", "The
wire: people"). It is all drawn only while the list's answer says
`truths: "on"`; off (or a server before it), there is no Knowledge tab,
its addresses show the Inbox's pane, and a `truth` line is a quiet line by
its words. A first load at a Knowledge address starts nothing (no pane,
no request) until the list's answer says on; off, the page shows what the
Inbox does, with no flash of the pane. A host wires nothing more than the two page addresses and, if
it has its own tokens, `--warning-fg` (below).

**The server decides; the page draws.** What the reader may do with a
fact is the server's `may` (`Workshop.Truth.May`: confirm, dispute,
dismiss, keep, withdraw, pin, unpin, retire); where the wire carries none
(a thread's lines, broadcast to everyone), a role-holder is offered only
"Wrong?" on a live fact. Which thread corrects which fact is the
server's too: a thread's `truth_id` and a disputed fact's
`correction_thread_id`, never a title. A refusal is shown as the server's
sentence on the row or control that was used.

- **A fact born in a thread** (`Workshop.Truth.lineView`, a `truth` line
  whose message carries its fact): a small mark, the line (a link to its
  page), one muted line (what happened, "Saved" or "Replaces #9"; who
  wrote it, "The agent" or "Bo's agent"; its tags; its age; where it
  stands: `unconfirmed`, `confirmed`, or `unreviewed` for a builder's no
  owner has confirmed, whoever else has), and "Wrong?" for a role-holder
  while it is live (`ws-wrong-m<message id>-<truth id>`). Several in a row
  stack tightly; each is its own row (`ws-truth-<message id>`), never part
  of an author's group. Disputed, replaced or retired, the line is struck
  and says "being corrected" (a link to its correction thread: the one
  the fact names, else the thread whose `truth_id` is it, else its page),
  "replaced by #N" (a link) or "retired"; "Wrong?" goes, its room kept. A
  `dispute` line is a quiet line by its words.
- **Cited facts** (`citedView`, under an agent's message with `cites`):
  a disclosure, "Used 3 facts" and "· 1 being corrected" when one is
  (`ws-cited-toggle-<message id>`, `aria-expanded`, its height the same
  open or shut), opening to a line each with who wrote it when a builder
  did, its age, where it stands and "Wrong?".
- **The "always read" strip** (`stripView`, over a new thread's empty
  log): "The agent reads N facts first" (`#ws-strip-toggle`), opening to
  the pinned lines; a builder's says whose and, while it is,
  "unreviewed"; an owner has Unpin on each (`ws-unpin-<id>`). Read once
  from `GET truths/pinned` when the list says facts are on, and again
  when the lobby says a pinned fact changed; a failed read or unpin says
  the server's sentence in the strip (`#ws-strip-error`).
- **The Knowledge tab** (`Workshop.Knowledge`, `#ws-tab-knowledge` beside
  Releases; the facts are its list column and the fact picked its item
  side, "The layout"). The section bar's three tabs and the gear fit at
  320, and selecting a tab moves nothing. The list: a search
  (`#ws-kn-q`, sent on Enter), the tags with All (pressed toggles), and
  five lists (`ws-kn-tab-<key>`, a tablist: the arrows, Home and End):
  Live (`state=live&sort=recent`), Verify these (`live`, `read`: the most
  read first, "Wrong?" on each), Unreviewed (`unreviewed`), Disputed and
  flagged (`flagged`), Ended (`ended`). The tags and the lists are rows
  that scroll sideways where they do not fit (at 320 and 390 wide), their
  last 24px fading so a cut item says more are there. A row
  (`ws-kn-row-<id>`) is the line (a link to its page; a pinned one says
  so, to a screen reader too), its tags, who wrote it when a builder did,
  "read N", its age and where it stands, and Confirm
  (`ws-kn-confirm-<id>`) where `may` says: on Verify these always (a fresh
  confirmation refreshes its date: "confirmed just now"); elsewhere while
  it is not settled for the reader (an owner: no owner has confirmed it; a
  member: nobody has). Its room is kept when it is not offered, so rows
  line up and nothing moves once it is pressed. More pages with More (a
  failure says so under it).
- **Live, without moving the list.** A fact that changes is read again
  alone (`GET truths/:id?part=truth`, not its story) and patched where its
  row stands; pages loaded with More stay. A fact the list has no row for
  (just born, or on a page not loaded) is counted once, and only when its
  state is one the open list can show (Live, Verify these and Unreviewed:
  live; Disputed and flagged: disputed or live; Ended: replaced or
  retired), on the tab's note line, "2 new or changed · Show"
  (`#ws-kn-fresh`; its room is kept: a fixed width on the note's line, or
  under 600px wide a line of its own, so it appearing moves nothing), and
  the list is asked again only when the reader presses it. On a short
  landscape screen (600px wide or more, 500px tall or less) the search and
  the tags share a line so the first fact is in view.
- **A fact's page** (`<base>/knowledge/<id>`, the back arrow
  `#ws-kn-back` to the list, which is kept): its state (LIVE, and
  UNREVIEWED beside it for a builder's no owner has confirmed) and pin,
  the line, "Use when", its body (`Workshop.Text.view`: words, backticks
  mono, and http(s) addresses as links that open in a new tab with
  `rel="noopener noreferrer"`, as agent messages are drawn), its tags; the
  acts `may` allows: Confirm (`#ws-truth-confirm`), Wrong?
  (`ws-wrong-page-<id>`), Pin or Unpin, Retire (a reason inline,
  `ws-ask-retire`); where it came from (its thread, who wrote it, "asked
  in a message by", born and what it replaces, confirmed by whom and their
  role, for a builder's whether an owner has reviewed it, its end); its
  open flags with their reasons and "Dismiss the flags"
  (`#ws-truth-dismiss`); its disputes with their threads; its history
  (each predecessor struck, a link); its pointers out and in as sentences
  ("Points to:", "Pointed to from:", with their notes); "Often used
  alongside" (`alongside` on the wire; left out when empty); the threads
  that cited it. On a phone each provenance label stands over its value.
  Every word on it that a person or agent wrote (a thread's title
  included) is drawn through `Workshop.Truth.clean`: bidirectional and
  invisible characters, tag characters, blank fillers and combining
  strike overlays left out, line and paragraph separators as spaces.
- **A correction thread** (a thread read with `correction`; in the list,
  a thread whose `truth_id` is set, marked "Correction"): a header card
  (`#ws-correction`): the fact struck, "Withheld from agents" while it is
  disputed, who disputed it and when, where it came from (and
  "unreviewed" for a builder's), its pointers, and how it ends, as `may`
  says: Keep it (`#ws-keep`, an owner) or Withdraw (the person who
  disputed it, an owner's own dispute too), else a line saying the agent
  proposes the fix. Keep it stays busy until the thread is read again. A
  refusal is the server's sentence beside the button, in the foot's own
  48px, so the card does not grow. Resolved, a stamp
  (`#ws-correction-stamp`): "Corrected: replaced by #N", "Corrected:
  retired", "Kept: the fact stands", "Withdrawn: the fact stands". The
  composer asks "Say why, in your own words" while it is open. Such a
  thread keeps its name (no pencil) and is never moved (no move button).
- **A reason, inline** ("Wrong?" and Retire; `Workshop.Truth.reasonForm`):
  under the control that opened it, never a dialog or an overlay: a
  labelled box (`ws-ask-input-<where>-<truth id>`, `ws-ask-input-retire`)
  that takes the focus as it opens, the send and Cancel, how many
  characters are left once fewer than a tenth remain (2,000 for a
  dispute, 200 for a retirement), and the server's refusal in a line kept
  for it (two lines, three on a phone; `role="status"`), so it appears
  without moving what follows. Escape or Cancel closes it and the focus
  goes back to the control that opened it; a dispute answered goes to the
  correction thread (`Go`) and its composer takes the focus; a retirement
  answered puts the focus on the fact's card. Sent, the send is busy (a
  second press sends nothing). The refusals: ten a day, seven days after
  an owner kept it against the reader, changed meanwhile.
- **Live in a thread.** A `truth` line arrives on the thread's channel
  like any message. The lobby's `activity` `{kind: "fact", id, state,
  pinned}` restates that fact's lines and citations in the open thread
  at once (a dispute strikes them), reads a correction thread about it
  again, asks the strip again when a pinned fact changed, and tells the
  Knowledge pane (above).
- **The bell.** A fact's entry is drawn as any bell row; its disc marks
  what happened (`event`): a warning for one disputed or flagged, a check
  for one corrected, a pin for a pinned one replaced. It names the fact
  by its number, never its words.
- **Words are text.** A fact's line, use-when, tags, a reason, a note and
  a body are untrusted: drawn with `Html.text` (a body with the message
  renderer's rules), never as HTML; a `@name` or `#12` in a fact is
  words, never a tag chip, a reference or a notification. Characters that
  can reorder or hide text (bidirectional controls U+202A to U+202E and
  U+2066 to U+2069, U+200B to U+200F, U+2060 to U+2065, U+FEFF, U+00AD,
  U+061C, U+034F, U+180E) are left out where a fact's words are drawn
  (`Workshop.Truth.clean`); the server keeps what it was sent.
- **Tolerant reading.** A message's `truth`, its `cites` and a thread's
  `correction` that cannot be read (a newer or broken shape) are taken as
  absent, never a failed read: the line is drawn by its words, a broken
  citation is left out. Inside a fact, `reads`, `confirmed_by.role`,
  `flags` and `may` have defaults too.

A message of any kind the page does not know is drawn by its words, as
text.

### Asides, reactions, typing

The page draws three things people do with each other (docs/workshop.md,
"Asides", "Reactions", "Typing"); a host wires nothing more for them.

- **Asides.** A message the server marks `aside` wears a dashed edge and
  one quiet line, "Aside · not sent to the agent"; each tag (`tags`, as
  written) is a small chip with the person's name now. Over the chips, a
  line that is always there (so nothing moves) says "Aside · the agent
  won't see this" once the words would tag someone
  (`Workshop.Text.tagged`: the composer's guess at the server's rule; the
  server decides). Typing `@` at the end of the words floats the
  Workshop's people over the composer (the reader left out), filtered as
  typed; a tap, or Enter or Tab on the chosen one (the arrows choose;
  Escape puts it away), puts `@<name> ` in. Without it, typed names work
  the same.
- **Reactions.** Each message has a control beside its bubble (a card, in
  its top line) that opens the server's set floating over the composer,
  the message outlined; a clear layer under it, a tap beside or Escape
  closes it. The control keeps its room: it fades in on hover with a mouse
  and is always there, quiet, on a touch screen. Under the words, a chip per
  kind used with its count, the reader's own lit (pressed again, taken
  back), who reacted in its tip (eight names, then "+N": the host's tip
  shows it on hover and keyboard focus). A touch screen has no hover, so
  a finger held on a chip for 450 ms (`workshop.js`; moving it first is a
  scroll and cancels) floats who reacted over the chip (`#ws-who`: the
  kind, then eight names and "+N more"), without toggling the reaction or
  opening the browser's menu or selection; a press anywhere else or
  Escape puts it away; a short tap still toggles the reader's own. A reader at the bottom of the thread stays
  there as chips come and go; anywhere else the browser holds what is on
  screen (`overflow-anchor`; a browser without it may shift by a chip's
  height). The glyphs are the server's (`reactions` on the thread's
  answer): the library's Elm names none.
- **Typing.** While the reader types in a thread the page sends `typing`
  at most once every 2.5 s (`workshopTyping`); others' names show in the
  same line as three dots and "Kim is typing" (two names, or "Several
  people"), forgotten five seconds after their last ping, at once when
  their message lands, and when they leave. With reduced motion the dots
  do not bounce. The agent's status keeps its own line under the title.

### The list's rows

Each row's second line ends with what happened in the thread, quiet and
on one line (no row grows): the agent's work in hand first ("Working"
with a pulsing dot, still under reduced motion, or "Queued" with a pause
mark; the agent's words in the tip; the newest message's line stays, and
a narrow row keeps the mark alone; docs/workshop.md, "Work in hand"),
then the discs of the people who wrote (four at
most, then "+N"; their names in the tip), a speech bubble and the
message count, and a rocket and the release count (its room kept while
there are none, so nothing moves when the first lands; each count keeps
two digits' room). A narrow row (under 300px of content: a 320px phone)
drops the discs and keeps the counts; the title, the time, the unread
badge, "Needs you" and the status are never pushed off (the preview gives
way). Live: a lobby line for a text counts one more and adds its author
the first time; a card, an answer or a release asks the list again.

A person's disc (`.ws-av.is-person`, the first letter of their name now)
is the same colour everywhere (the thread, the `@` picker, the list): one
of six, by account id, never the name: its place among the Workshop's
people (`people` on the list's and a thread's answer) in the order of
their ids, so up to six never share one and each keeps theirs while the
roles stay as they are; someone no longer among them, a hash of the id.

### Pins

Each row has the reader's own pin (docs/workshop.md, "The list", Pins): a
toggle at the end of its first line (`ws-pin-<thread id>`, beside the
row's link, never inside it; the line keeps its room, so nothing moves),
quiet until the row is hovered or focused, faint but there on a touch
screen. Its shape is its state: a filled pushpin while the thread is
pinned (the mark that says why it leads), the outline while it is not
(`.ws-ico-pin-solid` and `.ws-ico-pin`, one box, so nothing moves as it
flips). The thread's head has the same toggle beside Archive
(`#ws-head-pin`, its room always kept). Both say "Pin" or "Unpin" in their
tip and `aria-pressed`, and work from the keyboard. A pin moves the row at
once (pins first, a waiting card's first among them, then the other
waiting cards, then the rest, each by activity); the server says it to the
reader's other tabs (`pinned` on the lobby), which move it too. A refused
pin asks the list again.

### Thread references and names

- **The picker.** One picker serves `@` and `#`
  (`Workshop.Text.pickQuery`: the later of the two at the end of the
  words, at the start or after a character that is not a letter, digit or
  `_`). It floats just over the words' box (`.ws-input-box`), its left
  edge on the box's and never wider than it, at every width (the box is
  its anchor, not the foot), so it stays over the composer with the
  on-screen keyboard up. For `#` it lists the Workshop's threads but the
  open one, whose titles hold what follows the `#` (any case; a hyphen
  matches a space) or whose id starts with it, the open threads first,
  then the archived (marked "Archived"), each newest activity first, six
  at most. The threads are the list's and, the first time `#` is typed,
  one read of `GET ?archived=all` (the list's own door). A tap, Enter or
  Tab puts `#<id> ` in; an id typed in full offers nothing (it is a
  reference already, so Enter sends).
- **A reference** (`refs` on a message: the threads the server resolved)
  is a chip, `#` and the title now, cut with an ellipsis, the whole title
  its tip, a plain link to `<pageBase>/t/<id>` (the host's
  `onUrlRequest` pushes it: no reload). A rename the page hears (the
  lobby's `thread` line, the thread's own `thread` event) retitles chips
  and the picker at once. A `#` and digits the server did not resolve are
  words.
- **The name.** A pencil beside the thread's title (it keeps its room)
  opens the name for editing, as a tap on the title does: Enter or leaving
  the box saves, Escape cancels. The server decides who may (the thread's
  maker or an owner).

### Agents

A thread may belong to a builder, someone's own agent, rather than the
deployer (docs/workshop.md, "Agents"); the page draws who is who and a
host wires nothing for it.

- **Names.** An agent's message is `Author` `Agent { id, name }`
  (`Workshop.Api.AgentRef`; the deployer is `Workshop.Api.deployer`, id
  `Nothing`, "Agent"). A builder's group head is its avatar, its name
  (`.ws-agent-name`) and the AGENT chip; the deployer's is the avatar and
  the chip alone, as always. Two agents' messages are never one group.
  The list's preview names a builder ("Bo's agent: ..."); the viewer's
  caption too.
- **Who is listening.** A thread a builder owns (`Thread.agent`, `Just {
  id, name }`) leads the line under its title with "Listening: Bo's
  agent" (`#ws-head-agent`, its whole words in `data-tip`), then a dot and
  the status or the last activity; the name is cut before it could push
  the rest off, and the line keeps its 18px whether it is there or not. A
  thread the deployer owns (`Nothing`) draws the line as it always did.
- **Who set the status.** A status carries `agent` (`Workshop.Api.Status`,
  the builder that set it, `Nothing` for the deployer). In a thread a
  builder owns the status line leads with who set it ("Bo's agent:
  Working ...", "Agent: Deploying ..."); in the deployer's threads it reads
  as it always did. A builder's name is always "<username>'s agent", the
  server's.
- **A handover.** A message of `kind` "handover" is a row of its own
  (`Workshop.Page.Row` `Handover`, `#ws-handover-<id>`): a quiet block
  with the builder's name, "handed this to the deploying agent", the time,
  the ref on one line (cut, whole in its tip) and the words. It is no
  card and has no buttons: information, never an approval.

### The menu row

The host draws its own menu row into the Workshop. `Workshop.Menu` has
what it needs: `Menu.decoder` reads `{"role": "owner" | "member",
"unread": N}` (the server half's shape, which the host adds to its own
"who am I" answer for a role-holder only), and `Menu.dot membership` is
the row's unread dot (it keeps its room; lit while `unread > 0`). With the
bell up, give the dot the bell's live count:
`Menu.dot { membership | unread = Bell.unread bell }`.

### The bell

A bell for the host's bar, a role-holder's alone, so the reader sees at
once that the agent answered, wherever they are. A bare bell in one 44px
slot; a red count over its top right while threads have news from the
agent they have not read ("9+" past nine); pressed, a panel floating under
the bar (each row three lines in one fixed height: what happened, then its
own words on one line, cut with an ellipsis, then when and the thread's
name): the threads where the agent wrote, newest first, the unread ones
under NEW (tinted, bold, a red dot), the rest under EARLIER, twenty at a
time ("Older"), "No new activity" when there are none. A row says "The
agent wrote" or, for a card still waiting, "The agent asks to ship", then
when and the thread's title, and is a plain link to
`<pageBase>/t/<id>`. A tap beside the panel or Escape closes it.

What the panel shows is read as it arrives, each thread up to its own
newest moment (`POST bell/read`), which clears the count; news landing
while it is open still rings. Opening a thread on the page reads it too.
It is live without polling: it shares the page's lobby on the host's
socket and asks the count again (`GET bell`) on any message, card,
archive or rename, on the reader's own `read` (any tab), after a
reconnect, and when the tab comes back on screen.

```elm
-- only for a role-holder (and never while an operator views another account)
( bell, cmd ) = Bell.init config membership.unread   -- the count the host's "who am I" gave
Bell.view bell              -- in the bar; nothing in the bar moves
Bell.subscriptions bell     -- the lobby's lines, Escape, the tab coming back
Bell.update msg bell        -- ( Bell.Model, Cmd Bell.Msg )
Bell.close bell             -- on every address change (an entry was followed)
Bell.withConfig config bell -- a newer CSRF token
Bell.leave                  -- the reader no longer holds a role (signed out): stop listening
Bell.unread bell            -- the live count, for the menu row's dot
```

It never navigates: its rows are links the host's `onUrlRequest` pushes.
For anybody without a role the server answers its doors 404 and refuses
its lobby join, so draw nothing for them.

The panel and the clear layer under it are fixed (`.ws-bell-panel`,
`.ws-bell-scrim`, z-index 60 and 59), so the bar's own stacking must let
them float over the page (no `transform` or `filter` on an ancestor).
Set `--ws-bell-ground` to the bar's ground (the count's ring) and
`--ws-bell-top` to where the panel starts (by default
`--workshop-offset` plus 8px).

### The camera (optional)

A camera for the host's bar, on touch-first devices: the reader copies a
screenshot, taps, and a new thread opens with it attached and a line
saying where it was taken. Keep a `Camera.State` (`Camera.init`), draw
`Camera.view state` (only for a role-holder, and never on the Workshop's
own page), listen to `Camera.subscriptions` (only for a role-holder), and:

```elm
( state, cmd, shot ) = Camera.update extraLines cameraMsg model.camera
-- extraLines: the host's own caption lines, e.g. [ "theme: midnight" ]
-- shot = Just s: keep s, push Route.toPath base Route.Inbox, and when
-- that address arrives, Page.compose s on the page
```

### My agent

`Workshop.AgentPanel`, the view at `<pageBase>/agent` (`Route.MyAgent`),
reached by the gear by the Inbox tabs (`#ws-agent-open`); it fills the
pane as the releases do, with no overlay. It reads `GET agents` and shows
the reader's agent (its name, online or last seen, its threads), the main
agent's, the routing choice (`#ws-route-auto|mine|main`), and Add my
Claude (an owner: `#ws-agent-add`, then `#ws-agent-confirm`; a member:
`#ws-agent-ask`, then, approved, `#ws-agent-reveal`) or Remove my Claude
(`#ws-agent-remove`); for an owner, the pending requests
(`#ws-req-approve-<id>`, `#ws-req-decline-<id>`) and everyone's agents
(`#ws-agent-revoke-<id>`). A minted token shows once in `#ws-agent-token`
with Copy (`#ws-agent-copy`, the `workshopCopy` port) and the setup lines
from `Config.agentSetup`; it lives only in the view's model and goes when
the reader leaves the view. A thread's head says who listens ("Listening:
Bo's agent · offline", or "the main agent" where the reader may move it)
and, for the thread's starter or an owner where the starter has an agent,
ends its line with the move button (`#ws-move`, 22x18, its room taken
only in such a thread: nothing moves). A move is a quiet line.

### Telegram

`Workshop.Telegram`, a card at the end of "My agent", drawn for an owner
only (the panel reads `GET telegram` once it knows the reader is one;
docs/workshop.md, "Telegram"). Its states: not set up on this server
(`#ws-tg-off`); no bot (a password field `#ws-tg-token`, autocomplete off,
and Connect `#ws-tg-connect`); a bot waiting for its code (the bot's name
`#ws-tg-bot`, the code `#ws-tg-code`, Open the bot `#ws-tg-open`, a link
to `t.me/<bot>?start=<code>` in a new tab, Check `#ws-tg-check`, New code
`#ws-tg-newcode`); connected (`#ws-tg-state`, the switches
`#ws-tg-enabled` and `#ws-tg-excerpt`, `role="switch"`); a problem
(`#ws-tg-problem`); Remove (`#ws-tg-remove`, then `#ws-tg-remove-yes`).
The token leaves the model as soon as the server has it; the code lives
only in the card's model (a reload offers a new one). After a code is
shown the card checks on its own every four seconds for a minute, then
only on Check; a check of an older code is ignored. The status line
under the card (`#ws-tg-status`, an error or a note) always holds its
line, buttons keep their labels while busy (disabled instead) and the
switches are of fixed size, so nothing moves as it changes.

## Ports

Declared by the library; the JS installs listen on these names. **A host
must not declare ports with these names.**

| port | direction | module |
|---|---|---|
| `workshopOpen : { thread : Int } -> Cmd msg` | Elm to JS: join the lobby and a thread (0: none) | `Workshop.Page` |
| `workshopClose : () -> Cmd msg` | Elm to JS: leave, close the socket | `Workshop.Page` |
| `workshopScroll : String -> Cmd msg` | Elm to JS: `bottom`, `smooth`, `hold`, `release` | `Workshop.Page` |
| `workshopFocus : String -> Cmd msg` | Elm to JS: focus an element by id | `Workshop.Page` |
| `workshopTyping : () -> Cmd msg` | Elm to JS: the reader is typing in the open thread (`typing` up its channel) | `Workshop.Page` |
| `workshopViewer : String -> Cmd msg` | Elm to JS: the viewer's history entry, `open`, `close`, `forget` | `Workshop.Page` |
| `workshopIn : (Value -> msg) -> Sub msg` | JS to Elm: `{type, payload}` for channel events (`reactions` and `typing` among them), the lobby's `activity` and the reader's own `pinned`, `joined`, `scrolled`, `pasted`, `viewer-back`, `connection`, `react-who` (a long press on a reaction chip, or null) | `Workshop.Page` |
| `workshopCameraAnswer : (Value -> msg) -> Sub msg` | JS to Elm: the clipboard read's answer | `Workshop.Camera` |
| `workshopBell : Bool -> Cmd msg` | Elm to JS: the bell listens to the lobby (`True`) or stops | `Workshop.Bell` |
| `workshopCopy : String -> Cmd msg` | Elm to JS: put the panel's token on the clipboard, on the reader's tap | `Workshop.AgentPanel` |
| `workshopBellIn : (Value -> msg) -> Sub msg` | JS to Elm: the lobby's `activity`, `read` and `note`, and `joined` after each (re)join | `Workshop.Bell` |

## JavaScript

ES modules with no npm dependency of their own: the host passes Phoenix's
`Socket` class in.

```js
import { Socket } from "phoenix";
import { installWorkshop, installWorkshopCamera } from "<where this repo lives>/assets/js/workshop.js";

const app = Elm.Main.init({ flags: { csrf: csrfToken, workshop: me.workshop } });
installWorkshop(app, csrfToken, { Socket });
installWorkshopCamera(app); // only if the host draws the camera
```

`installWorkshop(app, csrfToken, opts)`:

| option | default | |
|---|---|---|
| `Socket` | (required) | Phoenix's `Socket` class |
| `socketPath` | `"/socket"` | where the host's endpoint mounts the socket the server half's channels live on |
| `socketParams` | `() => ({ _csrf_token: <current token> })` | the socket's connect params |
| `csrfMeta` | `"meta[name='csrf-token']"` | where a newer token is read from (else `csrfToken`) |

It also defines the `<workshop-zoom>` custom element (a host must not
define one of that name), listens for a paste into the composer
(`#ws-input`), and marks the main pointer on the root
(`<html data-pointer="coarse|fine">`: Enter sends on a fine pointer, and
is a new line on a touch screen, where the button sends).

`installWorkshopCamera(app, opts)` listens for taps on `#nav-camera`
(`Workshop.Camera.view`) and reads the clipboard inside the tap.
`opts.scheme` is `() => "dark" | "light"` for the caption; by default
`<html data-theme="dark">` is dark and anything else light.

Bundle them with the host's own bundler (esbuild, Vite, ...): they import
only each other, by relative path. No inline scripts and no external URLs.

## CSS

One plain stylesheet, no build step and no utility classes, so a host
with or without Tailwind imports it as it is:

```css
@import "<where this repo lives>/assets/css/workshop-tokens-example.css"; /* or the host's own tokens */
@import "<where this repo lives>/assets/css/workshop.css";
```

Every class is `ws-*`. The icons are Heroicons (MIT, Tailwind Labs) drawn
as CSS masks in the text's colour, so the host needs no icon library, and
the Elm uses no utility class: a Tailwind v4 host needs no `@source` line
for it.

### The tokens

`workshop.css` names no colour of its own: it reads these custom
properties, which the host defines (the light and dark values are
`workshop-tokens-example.css`'s). Colours must resolve per element by
`color-scheme` (`light-dark()`), because the image viewer locks its
subtree dark with `data-scheme="dark"` whatever the page's theme: a host's
tokens must honour `[data-scheme="dark"]` (`color-scheme: dark`, and
`color: var(--fg)` set again there), or the viewer is drawn light.

| token | what it is for | light | dark |
|---|---|---|---|
| `--surface-page` | the page's ground, the thread's | `#dfe3e8` | `#141a2c` |
| `--surface-raised` | panels: the list, the head, the foot, others' bubbles, cards | `#f5f6f8` | `#1c2130` |
| `--surface-sunken` | wells: fields, chips, the viewer's ground, a withdrawn card | `#eaedf1` | `#10152a` |
| `--surface-hover` | a row or button under the pointer, the active thread | `rgba(24,32,64,.06)` | `rgba(255,255,255,.06)` |
| `--surface-inverse` | ink fills: the unread badge, the pill, the version tag, the camera's hint | `#23243a` | `#bcc2d8` |
| `--surface-primary` | the primary fill: New thread, the switch when on | `#23243a` | `#ffd93d` |
| `--surface-idle` | a control at rest that cannot act yet (Send with nothing typed) | `#b9b9c2` | `#5d6380` |
| `--surface-scrim-soft` | the drop veil over the pane | `rgba(35,36,58,.35)` | `rgba(6,8,18,.45)` |
| `--person-0` .. `--person-5` | optional: the six colours of people's discs (without them: `--info-soft`, `--success-soft`, `--surface-sunken`, in turn) | `#f27ba1` `#62c370` `#b79cff` `#f7a877` `#6ec1ff` `#7fd3db` | the same |
| `--fg-on-person` | optional: a disc's letter (without it: `--fg`) | `#23243a` | `#23243a` |
| `--fg-strong` | the strongest ink: your own bubbles, the selected tab | `#23243a` | `#bcc2d8` |
| `--fg` | body text | `#23243a` | `#b4bacf` |
| `--fg-secondary` | a card's body, an unread preview | `#474c5f` | `#a3a9c2` |
| `--fg-muted` | quiet text: previews, status, archived titles | `#535869` | `#9aa0b9` |
| `--fg-hint` | the quietest: times, placeholders | `#7f8290` | `#9aa0b9` |
| `--fg-on-accent` | text on `--accent` | `#23243a` | `#23243a` |
| `--fg-on-inverse` | text on `--surface-inverse` | `#ffffff` | `#141a2c` |
| `--fg-on-primary` | text on `--surface-primary` | `#ffffff` | `#23243a` |
| `--fg-on-notice` | text on `--notice` | `#23243a` | `#23243a` |
| `--fg-on-danger` | the bell's count's figures, on `--danger` | `#ffffff` | `#ffffff` |
| `--fg-error` | a failed send's words, the composer's notice | `#e3453b` | `#ff8f84` |
| `--border` | hairlines | `rgba(24,32,64,.14)` | `rgba(255,255,255,.08)` |
| `--border-strong` | a focused field, an owner's chip, the live release | `rgba(24,32,64,.25)` | `rgba(255,255,255,.16)` |
| `--border-bold` | the Ship it button's and the Needs you tag's edge | `#23243a` | `#9aa0b9` |
| `--focus-ring` | keyboard focus | `#2f5fd0` | `#8fb0ff` |
| `--accent` | the agent: its avatar and chip, Ship it, Send when ready, Needs you | `#ffd93d` | `#ffd93d` |
| `--link` | links, others' names; an unread bell row's faint tint (6%) | `#2a56c2` | `#8fb0ff` |
| `--notice` | the menu row's unread dot | `#dcaa52` | `#dcaa52` |
| `--danger` | a failed send's ring; the bell's count and its rows' unread dot | `#e3453b` | `#e3453b` |
| `--warning` | the status dot while gating or deploying | `#d9a100` | `#d9a100` |
| `--warning-fg` | optional: words in the warning's tone ("unconfirmed", "being corrected", "Withheld from agents", a fact's mark); without it the secondary ink. As text, light: 5.26 to 1 on `--surface-page`, 5.78 on `--surface-sunken`, 6.27 on `--surface-raised`; dark: 10.35, 10.81, 9.60 | `#7a5400` | `#e9c46a` |
| `--success-fg` | an approved card's stamp, its "Live in", the LIVE chip (text) | `#1f7a45` | `#7ad9a2` |
| `--success-soft` | the same, their ground | `#e4f4e9` | `rgba(122,217,162,.12)` |
| `--info-soft` | your own bubbles' tint | `#e6f3ff` | `rgba(143,176,255,.12)` |
| `--skeleton` | loading blocks | `rgba(35,36,58,.07)` | `rgba(188,194,216,.08)` |
| `--code-bg` | a backticked span, a release's sha | `#eaedf1` | `#10152a` |
| `--code-fg` | their text | `#23243a` | `#b4bacf` |
| `--elev-card` | a ship card, the live release | soft drop shadow | darker |
| `--elev-pop` | the new-messages pill, the viewer's arrows | | |
| `--elev-raised` | the Ship it button | | |
| `--elev-float` | the camera's hint, the bell's panel | | |
| `--family-text` | the text face | system sans | |
| `--family-pixel` | the AGENT, SHIP and LIVE chips (8 to 9px capitals) | a pixel face, or monospace | |
| `--fs-xs`, `--fs-sm`, `--fs-body`, `--fs-md`, `--fs-xl` | type sizes | 11, 12, 13, 14, 17px | |
| `--round-sm`, `--round-md`, `--round-lg`, `--round-xl`, `--round-pill` | radii | 4, 8, 10, 14, 999px | |
| `--motion-fast`, `--motion-ease`, `--motion-ease-out` | transitions | 120ms, `ease`, `cubic-bezier(.2,.8,.2,1)` | |
| `--workshop-offset` | the height of the host's chrome above the page | `0px` | |

Two more are set for you: `--ws-vh` (the visual viewport's height, by
`workshop.js`) and the `--ws-*` aliases at the top of `workshop.css`
(override one there to retint a single part, e.g. `--ws-mine` for your own
bubbles), among them the bell's `--ws-bell-ground` (the count's ring: the
bar's ground, `--surface-page` by default) and `--ws-bell-top` (the
panel's top).

### Phone first

Carried over unchanged from the reference: fixed heights for the head, the
status line, the chip row and the composer; badges and the menu dot keep
their room; every image box is reserved from its stored size before a byte
loads; the pill, the viewer, the camera's hint, the drop veil and the
bell's panel, the `@` and `#` picker and the reactions float; a
reference's chip is one line in the words' flow; the line over the
chips (typing, the aside warning) is always there; the bell's count sits
over its icon.
Nothing moves when a control changes. Check a host's integration at 390
and 320 wide in portrait and 844x390 in landscape.

## Tooltips

Controls carry `data-tip="..."` (never `title`) and always an
`aria-label` too. The host supplies the tooltip behaviour: one script that
shows an element's `data-tip` on hover and focus and pins it on a tap. The
library ships none, and works without one (every control is labelled).

## The DOM contract

The JS finds the page by these ids and classes, which the Elm draws:
`#ws-log` (the thread's scroller), `#ws-input` (the composer, whose
`keydown` the page reads for the `@` picker), `.ws`
(the page), `#nav-camera` (the camera), `ws-thumb-<id>` (a thumbnail, for
focus), and `<workshop-zoom>` (the viewer's stage). The page also draws
`#ws-typing`, `#ws-aside-warn`, `#ws-mentions` (inside `.ws-input-box`),
`#ws-rename-open`, `#ws-who`, `#ws-head-pin`, `ws-pin-<thread id>`, `#ws-react-pick`,
`ws-react-<message id>` (a message's reaction control), `ws-truth-<message id>`,
`ws-cited-<message id>`, `ws-cited-toggle-<message id>`, `#ws-strip`, `#ws-strip-toggle`,
`ws-unpin-<id>`, `#ws-correction`, `#ws-keep`, `ws-ask-*`, `#ws-knowledge`,
`#ws-truth-page`, `#ws-tab-knowledge`, `#ws-tab-skills`, `#ws-skills`, `#ws-sk-page` and the `ws-kn-*`, `ws-sk-*` and `ws-truth-*` ids inside the pane, `#ws-releases`, `#ws-rel-detail`, `ws-rel-row-<version>`, `#ws-new`, `#ws-new-empty`, `#ws-head-agent`
(who is listening), `#ws-move` (move the thread), `#ws-agent-open`,
`#ws-agent-panel` and the `#ws-agent-*`, `#ws-route-*` and `#ws-req-*`
ids inside it, and `ws-handover-<message id>` (a handover); every message row (a message, a card, a handover, a quiet line, a fact line) carries `data-msg-id="<message id>"`. The bell draws
`#ws-bell`, `#ws-bell-count`, `#ws-bell-panel` and `#ws-bell-*` inside it. Keep them out of the
host's own markup.

## What the client asks the server

All under `Config.apiBase`, every answer the `{ok, ...}` envelope, every
request with `x-csrf-token`:

| request | |
|---|---|
| `GET ?before=`, `GET ?archived=all&before=` | the list |
| `GET threads/:id?before=` | a thread |
| `POST threads`, `POST threads/:id/messages` | a message: JSON `{text, client_ref}`, or multipart (`text`, `client_ref`, `images[]`) when it carries images |
| `POST threads/:id/read`, `/title`, `/archive`, `/unarchive` | |
| `POST threads/:id/pin`, `/unpin` | the reader's own pin |
| `POST messages/:id/answer` | `{answer: approve \| decline}` (any owner; the first answer stands) |
| `POST messages/:id/react` | `{reaction}`: the reader's reaction on or off |
| `GET releases?before=` | the releases |
| `GET bell?before=` | the bell's entries and count |
| `GET truths?state=&sort=&q=&tag=&before=`, `GET truths/pinned`, `GET truths/:id` | the Knowledge tab, the strip, a fact's page |
| `GET skills`, `GET skills/:name` | the skills list and a skill's page |
| `POST truths/:id/confirm`, `/dispute`, `/dismiss`, `/keep`, `/pin`, `/unpin`, `/retire` | Confirm, Wrong?, Dismiss the flags, Keep it or Withdraw, Pin, Unpin, Retire |
| `POST bell/read` | `{items: [{kind, subject, at_ms}]}`: what the bell's panel showed, read |

The socket joins `workshop:lobby` (`activity`, and the reader's own
`read`, `note` and `pinned`) and `workshop:<id>` (`message`, `card`, `status`, `thread`,
`reactions`, `typing`), and sends `typing` up the thread's channel. Images are fetched by the `url`
each message carries.

## Checks

```
npm ci
bin/check-client   # elm make on the harness and the gallery, elm-test, elm-format --validate, node --check
```

## The gallery

`elm/gallery/` (dev only: no host compiles it, and nothing in it is
shipped) draws every knowledge surface with the real page and bell from
fixtures, in light and dark, with no request leaving it: a born line and
each of its states, the cited row shut and open, the strip for an owner
and a member, each Knowledge tab and its empty words, a fact's page for
an owner and a member and once ended, a correction thread for an owner,
the disputer and another member, open and resolved, "Wrong?" open and
refused, the bell's fact entries and the list's correction row, and the
page with facts off. It answers a few presses itself as the server would
(Confirm, Dispute, Keep it, Retire, a pin or unpin: a refusal or a
confirmation), so a state can be measured before and after it changes
(its page's own focus moves, a port, are not run there). It is built
from `elm/gallery/Gallery.elm` by `bin/gallery` into
`elm/gallery/gallery.js` (ignored by git); neither `elm/` nor
`bin/gallery` is in the hex package (`mix.exs`'s `files`).

```
bin/gallery        # builds elm/gallery/gallery.js (ignored by git), prints the page to open
```

Open the printed `file://` address; `?s=<surface>&scheme=light|dark`
draws one surface (the list of them is the page itself). A new piece
appears there before it is done.
