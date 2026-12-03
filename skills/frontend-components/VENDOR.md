# frontend-components: sources

Drafted 2026-12-02. Every source below was fetched as text, pinned where it is
a repository, and read in full before use (exceptions noted). Nothing is
fetched or run when the skill is used.

## Verbatim (licence text travels in LICENSE-upstream.txt)

| Quote in SKILL.md | Source | Licence |
|---|---|---|
| "Loading buttons show spinner and keep original label." | vercel-labs/web-interface-guidelines `AGENTS.md` @ 434b7f91364665f2f733b310ec54809bf8f37937 | MIT, Copyright (c) 2025 Vercel Labs |
| "Skeletons mirror final content to avoid layout shift." | same file | same |
| "`className` for layout, not styling." | shadcn-ui/ui `skills/shadcn/SKILL.md` @ c1ead5c92572ce6e95dc7bb3221feaf2b3aa59a7 | MIT, Copyright (c) 2023 shadcn |

Everything else in SKILL.md is restated in our own words, including the Elm
example (written for this skill).

## Restated (ideas only, no wording copied)

- **shadcn-ui/ui** @ c1ead5c92572ce6e95dc7bb3221feaf2b3aa59a7, MIT, (c) 2023
  shadcn. Files read: `skills/shadcn/SKILL.md`, `rules/styling.md`,
  `customization.md`, `design-system-page.md`, `scripts/showcase-coverage.mjs`
  (read as text, not run). Took: use existing components first, built-in
  variants before custom styles, semantic colours only, no z-index on
  overlays, the order variant > token > new variant > wrapper; the design
  page's pinned state matrix (hover/focus/active forced through a
  `data-preview` attribute), edge-case rows (long, empty, error, loading), and
  the coverage-script idea (every component referenced by the showcase).
  Quality: strong and current; React/Tailwind/CLI-specific, so only the
  principles transfer.
- **vercel-labs/web-interface-guidelines** @ 434b7f9…, MIT. `AGENTS.md`
  read in full. Took: 24px / 44px targets, visible `:focus-visible`, no
  `transition: all`, animate transform/opacity only, tabular numbers,
  design empty/error states, increase contrast on hover/active/focus.
  Quality: strong checklist, framework-neutral; not about reuse at all.
- **addyosmani/web-quality-skills** @ afa8da942115f2961fdbfa80807ea0b232ff6c00,
  MIT, Copyright (c) 2026 Addy Osmani. Read `skills/core-web-vitals/references/CLS.md`
  and `skills/accessibility/SKILL.md`. Took: reserve slots for content that
  appears, `hadRecentInput` (shifts after input are not CLS), aria-disabled
  vs native, target size 2.5.8. Quality: strong on CLS and WCAG 2.2; nothing on
  component reuse.
- **NoRedInk/noredink-ui** @ 5feb5bc1464181eab1ada30c96127285fb4d3818,
  BSD-3-Clause, Copyright (c) 2017, NoRedInk. Read `README.md`,
  `.github/pull_request_template.md`, `forbidden-imports.toml`,
  `review/src/ReviewConfig.elm`, `src/Nri/Ui/Button/V10.elm` (all 1336 lines).
  Took: the attribute-list API shape (opaque `Attribute msg` wrapping
  `Config -> Config`, folded over defaults), "review existing components
  before creating one", a catalog entry with every configurable version per
  component, disabled via `aria-disabled` with the click handler removed,
  versioned modules plus forbidden imports to retire old pieces. Lesson taken
  against it: V10 exposes `css` and `custom` escape hatches and 16 width
  helpers; the skill forbids escape hatches. Quality: strong real-world
  reference; its README admits the library is currently unowned.
- **jfmengels/elm-review** 2.16.6 (package README and `Review.Rule` docs),
  BSD-3-Clause. Took: custom rules are meant for "use a common Button
  component"; `elm-review suppress` as the ratchet; `--extract` with
  `withDataExtractor` for inventory data; API names verified in docs.json.
- **NeoVier/elm-review-no-function-outside-of-modules** 2.0.0 (repo now
  henriquecbuss/elm-review-no-function-outside-of-modules @
  1b368385d04a5b57d1f18b16a4cbb2c6ebb76091), BSD-3-Clause. Read README,
  docs.json and the rule source. Verified: `rule : List ( List String, List
  String ) -> Rule`, exact string match on fully qualified function and on
  current module name (no wildcards).
- **jfmengels/elm-review-common** 1.3.5, BSD-3-Clause: `NoDeprecated` docs read
  (`@deprecated` in a doc comment or "deprecated" in the name; pairs with
  suppression to "stop the bleed").
- **AndyOGo/stylelint-declaration-strict-value** @
  951ec9dc305acdfa8a64a8cd6877635cfc7a6aa1, MIT, Copyright (c) 2016 Andreas
  Deuschlinger. README read (option sections in full, repetitive examples
  skimmed). Took: rule `scale-unlimited/declaration-strict-value` with property
  regexes; note its defaults `ignoreFunctions: true` let `rgb()`/`oklch()`
  through, so set it false.
- **Tailwind CSS docs, "Theme variables"** (tailwindcss.com/docs/theme,
  accessed 2026-12-02): `--color-*: initial` removes the default palette
  utilities. Restated only.
- **web.dev "Cumulative Layout Shift"** (web.dev/articles/cls, accessed
  2026-12-02; Google site content is normally CC BY 4.0, not confirmed on the
  fetched page): 500 ms input exclusion, transform not top/left. Restated only.
- **bitovi/ai-enablement-prompts** @ df229b123a1b590bbc8d46a37a0b16dd8fda53d8,
  MIT, Copyright (c) 2025 Bitovi, `plugins/react/skills/component-reuse/SKILL.md`:
  the inventory table (need / found / where / decision) before any UI work.
  Its WRAP option (a thin wrapper per page) was not taken: it breeds the
  near-duplicates this skill prevents.
- **mwillbanks/agent-skills** @ 1a26e4e87bdf6c5e664cd3b1bfc1fbe0d3a250f5,
  Apache-2.0, `.agents/skills/frontend-system-discipline/SKILL.md`: the
  required order (component > token > shared pattern > local > new
  primitive) and "no token for a one-off". Restated only.
- **anthropics/skills** `skills/frontend-design/SKILL.md` @
  6e83444ffacecd38b93d1be8381967de84a427f6, Apache-2.0: read; about
  distinctive visual direction for new designs, not discipline inside an
  existing system. Nothing taken beyond "visible keyboard focus" and
  "an action keeps the same name", both common knowledge.
- **Storybook AI docs** (storybook.js.org/docs/ai and /docs/ai/mcp/overview,
  accessed 2026-12-02): an agent lists documented components and reads one's
  docs before building; the components manifest is the inventory. Restated
  only; no licence footer on the page.

## What a specialist should double-check

- (Superseded: compiled in the specialist pass below.) The Elm example was first checked by hand
  against elm/html 1.0.1 (`Html.button`, `Attr.classList`, `Attr.attribute`,
  `Attr.type_`, `Events.onClick`) and Elm 0.19 rules (no shadowing, no
  multi-name annotations); structural `/=` on a custom type without functions
  is legal.
- `aria-disabled` versus native `disabled`: the skill lets the host pick one
  rule; an accessibility specialist should confirm the host's choice.
- Tailwind v4 derives spacing utilities from one `--spacing` multiplier, so
  `p-13` is valid without an arbitrary value; "no new spacing values" needs a
  host test, not just theme config. Confirm against the host's Tailwind
  version.
- The frame-by-frame timings (0/50/150/300 ms) are a heuristic, not a
  standard.

## Specialist pass (2026-12-02)

- The `Ui.Button` snippet was compiled with Elm 0.19.1 (`elm make`) in a
  scratch application using elm/core 1.0.5, elm/html 1.0.1, elm/json 1.1.4,
  elm/browser 1.0.2, elm/url 1.0.0, elm/http 2.0.0, elm/virtual-dom 1.0.5,
  and is elm-format 0.8.8 clean (`--validate` reports nothing). It was
  shortened to two options (`secondary`, `loading`); busy drops the click
  handler and sets `aria-disabled` and `aria-busy`. Two elm-test tests
  (elm-explorations/test 2.2.0, elm-test 0.19.1-revision16) pass against it:
  a loading button produces no click event; a ready one sends its message.
- `NoFunctionOutsideOfModules.rule : List ( List String, List String ) ->
  Rule` confirmed in NeoVier/elm-review-no-function-outside-of-modules 2.0.0
  docs.json; an empty allowed list forbids the function everywhere (source
  at henriquecbuss@1b36838: `member fn forbidden && not (member module allowed)`).
  `NoDeprecated` confirmed in jfmengels/elm-review-common 1.3.5.
- CLS's 500 ms input exclusion kept as cited (web.dev).

## Review fixes (2026-12-02)

- One sentence: the examples are Elm, the rules hold for any front end.
- Touch target worded as in accessibility: 24 by 24 CSS px is the WCAG 2.2
  AA minimum (2.5.8), 44 by 44 preferred on touch-first screens (2.5.5 is
  AAA). The top paragraph re-wrapped and the blank line before the first
  code fence dropped (CommonMark lets a fence interrupt a paragraph) to stay
  at 180 lines.
