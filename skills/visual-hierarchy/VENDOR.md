# visual-hierarchy: sources

Written 2026-12-02 for this library. Every source below was fetched as text
and read in full (exceptions noted), its licence checked on the source
itself (the repository's LICENSE file, or the publisher's stated terms).
Nothing is fetched or run when the skill is used. No script, hook or tool
wiring was taken from any upstream skill.

## Verbatim (notice in LICENSE-upstream.txt)

| Quote in SKILL.md | Source | Licence |
|---|---|---|
| "Avoid using multiple default buttons on a single page. Having more than one main call to action reduces their impact, and makes it harder for users to know what to do next." | GOV.UK Design System, Button (alphagov/govuk-design-system @ 8ab4698a, `src/components/button/index.md`; https://design-system.service.gov.uk/components/button/) | Open Government Licence v3.0 (site footer: "All content is available under the Open Government Licence v3.0, except where otherwise stated"), Crown copyright. Attribution carried in LICENSE-upstream.txt. |

Everything else in SKILL.md is written in our own words.

## Restated (ideas only, no wording copied)

| Source (read 2026-12-02) | Licence | Taken |
|---|---|---|
| GOV.UK Design System: Button, Layout, Summary list (summary cards), Inset text (alphagov/govuk-design-system @ 8ab4698a) | OGL v3.0 (content); MIT (repo code) | Simplify or split a page before adding calls to action; destructive (warning) buttons only for a final confirmation and never relying on red alone; verb labels in sentence case; avoid disabled buttons; long text in a column of about 75 characters; containers (summary cards, inset text) used sparingly and only for a real grouping. |
| IBM Carbon: Button usage, Tile, Tag, Empty states (carbon-design-system/carbon-website @ 5e9cd1da) | Apache-2.0 | One primary per page; never two high-emphasis buttons in a group; secondary only beside a primary; quiet (ghost) buttons in dense regions; more than three actions go in a menu; verb + noun labels; tags only to label, categorise or filter, never as links; empty-state anatomy (say what fills the space, offer the action, a secondary as a link). |
| material-components/material-web `docs/components/button.md` @ 22a1b9f7 | Apache-2.0 | The emphasis ladder: filled for final, important actions; tonal or outlined for medium emphasis; text buttons for the least. |
| pbakaus/impeccable `.agent/skills/impeccable/` (layout, typeset, distill, quieter, critique rubric) @ 69b9fe28 | Apache-2.0 (no copyright line in LICENSE; README credits Anthropic's frontend-design as its start) | Name the primary path before layout; group by proximity before containers; never nest cards; one primary, a few secondary, the rest tertiary or in a menu; a deliberate spacing rhythm; blur test for primary/secondary/groups; prose 45 to 75 characters; adjacent type roles must be distinguishable. |
| anthropics/skills `skills/frontend-design/SKILL.md` @ 6e83444f | Apache-2.0 (folder LICENSE.txt) | "Spend boldness in one place"; identical rounded cards as a tell of generated design; an empty screen as an invitation to act; verb labels, the same name for an action through a flow; lines under 80 characters. Mostly aesthetic direction; used for critique ideas only. |
| vercel-labs/web-interface-guidelines `AGENTS.md` @ 434b7f91 | MIT, Copyright (c) 2025 Vercel Labs | Deliberate alignment to grid and edges; design empty and dense states; no dead ends; status cues not colour-only; confirm or allow undo for destructive actions; the URL reflects state; 16px input floor on mobile. |
| W3C WCAG 2.2, Understanding 1.4.1 Use of Color and 1.4.8 Visual Presentation | W3C Document License | Colour never the only cue (the greyscale test is how this skill checks it); width no more than 80 characters (1.4.8, AAA: used as the upper bound). |
| Nielsen Norman Group: visual hierarchy; F-shaped pattern; text scanning patterns; progressive disclosure; proximity; common region; cards; "you are here" navigation | All rights reserved | Three sizes and limited contrast variations; squint or blur test; headings carrying the information; progressive disclosure beyond two levels loses people; proximity before borders, a boundary overpowering other grouping, decorative boxes as clutter; cards for heterogeneous items, lists for items to scan or compare; show where the person is, with a cue strong enough not to be missed. Paraphrased; no text copied. |
| Apple Human Interface Guidelines: Layout, Buttons, Alerts, Split views | All rights reserved (Apple website terms) | Reading order top and leading first; alignment for relation, indentation for subordination; never give the primary role to a destructive button because people press it without reading; keep the selection highlighted in a list-detail layout. Paraphrased; no text copied. Note: Apple allows "one or two" prominent buttons per view; this skill keeps one. |
| Baymard Institute, line length readability (2022) | All rights reserved | Body text about 50 to 75 characters a line (consistent with the range used). |

## Read and not used, or rejected

- nextlevelbuilder/ui-ux-pro-max-skill @ 9ef93c0d (MIT, Copyright (c) 2024
  Next Level Builder): a broad checklist; attributes rules to platform
  guidelines without sources and contradicts itself on line length. Used only
  to cross-check that nothing major was missing.
- Shopify Polaris (modified MIT restricted to Shopify-related use) and the
  Atlassian Design System (use limited to its add-ons, no derivative works):
  licences forbid reuse; their advice matched the sources above and nothing
  was taken from them.
- Refactoring UI (a commercial book): not openly licensed; not used.
- Material Design 3 site (m3.material.io): pages did not render as text and
  its licence could not be confirmed on the site; the Apache-2.0
  material-web docs were used instead.
- The "Z-pattern": no primary source supports it for app screens (the
  research on reading patterns names F, spotted, layer-cake and commitment);
  left out.

## Fact-check notes and disagreements

- **One primary per view.** Carbon, GOV.UK, Atlassian, Polaris (per card)
  and impeccable agree; Apple allows one or two prominent buttons. The skill
  keeps one per view, a dialog or a card's own actions counting as their own
  view (Carbon exempts header, dialog and side panel; Polaris counts per
  card).
- **Button placement** differs between systems (GOV.UK and Carbon full-page:
  leading; dialogs in Carbon and Apple: trailing). The skill says to follow
  the host's convention consistently rather than pick one.
- **Line length.** WCAG 1.4.8: at most 80 (AAA); GOV.UK about 75; Baymard
  50 to 75; impeccable 45 to 75. The skill says about 45 to 75, never past 80.
- **Text levels.** NN/g: at most three sizes; impeccable: three or four.
  The skill says three levels per screen (a type scale may define more).
- **Containment.** No single source lists the justified reasons for a box
  (an input, a message, a code block, a pending decision, the selected row,
  mixed browsable items); that list is this library's synthesis of the
  proximity, common-region and cards guidance above, held as a rule of
  this library. Likewise "long-form text on the surface, not in a card" is
  supported only indirectly (a capped content column; cards for short,
  related pieces). Treat both as house rules.
- **The one-second and greyscale tests** are practitioner techniques with no
  primary source found (the five-second test's research basis is disputed);
  they are written as checks to run, not as cited findings. The squint/blur
  test is supported by NN/g and impeccable.

## Unverified

- Copyright holders for the two Apache-2.0 skill folders (anthropics/skills,
  pbakaus/impeccable): their LICENSE files name none.
- WCAG 2.5.8 target sizes were not re-read for this skill (they are
  skill:accessibility's).
