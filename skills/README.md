# Skills

A skill is a procedure or a piece of stack know-how that an agent loads
when the task calls for it: a folder holding a `SKILL.md` (a short
frontmatter saying when to use it, then the text) and any reference files
it points to. An agent reads the frontmatter of every skill it has and
loads a skill's text only when the task matches.

Skills here are general: how to write a migration that a rolling deploy
survives, how to find a bug's cause, how to review a change for security.
Facts about one app (its commands, ports, branches, rules) are not skills:
they live in the host's own instructions (`AGENTS.md`) or its knowledge
base, and where a skill and the host's rules disagree, the host's rules
win. A skill is how-to; it never grants permission to do anything
(docs/agent.md, "Skills").

A host copies these into its own repo with `mix workshop.skills --write`,
each as `.claude/skills/workshop-<name>/`, managed and checked by a test
(docs/host.md, "Skills"). The copy is the host's to read, never to edit:
a change belongs here.

There are two kinds. **Process skills** are how a team works through the
Workshop: the session's loop, briefing a build agent, an independent
review, mocks before a build, shipping on an owner's card, care with
production data. They sit on top of the rules in docs/agent.md, never
loosen them, and are written here, from practice. **Stack skills** are
technology know-how (PostgreSQL, Ecto, Phoenix, Elm, accessibility,
debugging) that holds in any app on that stack, whether or not it carries
the Workshop; several adapt checked third-party material. An agent starts
every session working through the Workshop with `the-loop`, which points
at the rest.

## The rules of this folder

- **A tight set, grown slowly.** A skill earns its place by being needed
  across apps and by being right. Fewer, checked skills beat many.
- **One folder per skill**, named in lowercase words joined by hyphens
  (the copy adds the `workshop-` prefix). The frontmatter's `name` is the
  folder's name; `description` starts "Use ..." and says what the skill
  is not for, so it loads only when it should (at most 400 characters).
- **Every skill has a `VENDOR.md`**: its sources, each pinned to a commit
  or dated, each source's licence, what was taken (verbatim or restated)
  and what was dropped, every claim corrected against a primary document,
  and what was verified and how (a run, a compile, the source of a pinned
  version), with what is still unverified said plainly.
- **Markdown only.** `.md` files and plain-text licence notices: no
  script, no hook, no tool grant, no remote endpoint, no instruction to
  fetch, install or run anything from the internet. No URL in a `SKILL.md`
  or a reference file (sources are cited in `VENDOR.md`). No symlink, no
  dotfile, LF line endings only (`.gitattributes` keeps git from
  converting them; the copy refuses all three).
- **Third-party text only where its licence allows**, with its notice
  carried verbatim beside it in `LICENSE-upstream.txt`. Share-alike
  wording is restated in new words or left out.
- **A reference to another skill is written `skill:<name>`** (the
  library's name, as in `skill:postgres-migrations`). The copy turns it
  into the host's name, `workshop-<name>`; a name that is no skill here
  fails the copy and a test. Never write the `workshop-` name by hand.
- **Short.** A `SKILL.md` is at most about 180 lines, frontmatter
  included (a test fails past 185). Detail that only some tasks need goes
  in a reference file the skill names.
- **No names**: no app, product, person or company, except the platform a
  skill is about and upstream attribution in `VENDOR.md` and licences.

`test/workshop/skills_library_test.exs` holds every rule a test can hold,
for every skill here now and every one added later.

## Proposing a change

A pull request. A new skill, or a changed claim in one, comes with its
fact-check in `VENDOR.md`: each claim traced to a primary source (the
manual, the library's source at the pinned version, the specification) or
to a run whose output is recorded, and the licence of anything copied.
A claim nobody could check is removed or worded as something for the host
to check. Hosts receive the change on their next upgrade, when
`mix workshop.skills --write` shows it in their diff.

## Licensing

The words written for this library are under the library's licence
(`LICENSE`, MIT). Where a skill adapts or quotes a third-party work, that
work's notice travels in the skill's `LICENSE-upstream.txt`, verbatim and
pinned to the commit read, and `VENDOR.md` says which parts it covers. A
host's copy carries the same files.

## The skills

| skill | use when | origin | licence |
|---|---|---|---|
| `the-loop` | process: the start of every agent session working through the Workshop, and each wake | original | the library's (MIT) |
| `briefing-a-builder` | process: handing a build to a build agent, and reading its report | original | the library's (MIT) |
| `independent-review` | process: a built change needs a fresh second reader before merge, or you are asked to review one | original | the library's (MIT) |
| `mocks-first` | process: a request changes how a screen looks or is laid out, before any build | original | the library's (MIT) |
| `shipping` | process: the deployer session carding, verifying and shipping a merged change | original | the library's (MIT) |
| `knowledge-base` | process: answering from the docs and their questions, keeping answers in docs, data questions as a saved query and a chart | original | the library's (MIT) |
| `production-data` | process: reading or writing production data, an operator task, a migration or a secret | original | the library's (MIT) |
| `accessibility` | building or reviewing web UI for WCAG 2.2 AA: markup, focus, contrast, motion, forms, dialogs | adapted from two MIT checklists, corrected against the W3C documents | MIT; two upstream MIT notices |
| `diagnosing-bugs` | a bug, failing or flaky test or regression whose cause is not yet known, before any fix | adapted from two MIT skill collections | MIT; two upstream MIT notices |
| `elm-client` | writing or changing Elm 0.19 client code: state, modules, decoders, ports, routing, tests | written here; one type follows an MIT example app | MIT; one upstream MIT notice |
| `frontend-components` | adding or changing a UI element in an app with shared view modules, tokens or a gallery | written here; three short MIT quotes | MIT; two upstream MIT notices |
| `postgres-migrations` | writing or reviewing an Ecto migration that runs while the previous release serves | short code passages from an MIT guide; other ideas restated | MIT; one upstream MIT notice |
| `postgres-queries` | a PostgreSQL or Ecto query is slow or about to run on a large table | ideas restated from an MIT skill, checked against the manual | MIT; upstream MIT notice as a courtesy |
| `security-review` | asked to security-review or audit a change, above all one touching auth, sessions, uploads, raw SQL, redirects, outbound HTTP or sockets (Elixir, Phoenix, Ecto, Elm; detail in `elixir-phoenix.md`) | written here from primary docs; ideas only from an Apache-2.0 skill | MIT; upstream Apache-2.0 text kept as a precaution |
| `visual-hierarchy` | before designing or changing any screen, panel, list, form, empty state or navigation, and reviewing one: what the eye hits first, the one primary action, boxes only for a reason, the glance tests | written here; one OGL sentence, ideas from MIT and Apache-2.0 design systems and skills | MIT; the OGL attribution |
| `verify-before-done` | right before reporting work done, a bug fixed, tests passing or a pull request ready | adapted from an MIT skill | MIT; one upstream MIT notice |

Each skill's `VENDOR.md` names its sources and pinned commits.
