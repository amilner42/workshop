# VENDOR: accessibility skill

## Sources

### 1. addyosmani/web-quality-skills

- URL: https://github.com/addyosmani/web-quality-skills
- Path: `skills/accessibility/` (`SKILL.md`, `references/A11Y-PATTERNS.md`,
  `references/WCAG.md`), all read in full
- Commit: `afa8da942115f2961fdbfa80807ea0b232ff6c00`
- Licence: MIT (repo `LICENSE` file; the skill's frontmatter also says `license: MIT`)
- Copyright line (from LICENSE): `Copyright (c) 2026 Addy Osmani`

### 2. vercel-labs/web-interface-guidelines

- URL: https://github.com/vercel-labs/web-interface-guidelines
- Paths: `command.md`, `README.md`, `LICENSE`, all read in full
  (`AGENTS.md` and `install.sh` were not used and not executed)
- Commit: `434b7f91364665f2f733b310ec54809bf8f37937`
- Licence: MIT. A `LICENSE` file exists at that commit (verified; not only a
  README statement).
- Copyright line (from LICENSE): `Copyright (c) 2025 Vercel Labs`

### 3. W3C primary documents (fact-checking only, nothing quoted)

- WCAG 2.2: https://www.w3.org/TR/WCAG22/
- Understanding docs: https://www.w3.org/WAI/WCAG22/Understanding/
- WAI-ARIA 1.2: https://www.w3.org/TR/wai-aria-1.2/
- MDN (live regions, `<dialog>`), for behaviour notes.

WCAG text is under the W3C Document License
(https://www.w3.org/copyright/document-license-2023/), which requires a link,
the W3C copyright notice and status on copies and does not generally permit
modified derivatives. SKILL.md therefore quotes no WCAG text: success
criterion numbers, titles, levels and thresholds are facts restated in our
own words. No W3C notice is needed.

## What was taken

Nothing is copied verbatim beyond short, generic technical fragments that
both sources and common practice share (for example the `.visually-hidden`
declaration list from source 1, `outline: 2px solid currentColor;
outline-offset: 2px` from source 1, attribute names). Everything else is
restated and reorganised.

From source 1 (ideas restated): native elements before ARIA; icon-button
names with `aria-hidden` icons; decorative `alt=""`; focus-visible styling
with `currentColor`; 2.4.11 and sticky bars; 2.5.8 target size and its
exceptions (expanded from the spec); 2.5.7 drag alternatives (move buttons);
reduced motion; form labels with `aria-describedby` and `aria-invalid`;
focus the first error on submit; `autocomplete`; live regions; native
`<dialog>`; page `lang`; skip-to-content idea folded into landmarks; the
visually-hidden class.

From source 2 (accessibility items only, translated from React/Tailwind to
plain HTML/CSS: `onClick` -> click handler on a `div`, `htmlFor` -> `for`,
`outline-none`/`focus-visible:ring-*` -> CSS `outline` / `:focus-visible`,
`<Link>` -> `<a href>`, `spellCheck={false}` dropped): links are links;
`:focus-within` for compound controls; overlays never cover focus; never
block paste or typing; keep submit enabled until submission starts; label
and control share one hit target, no dead zones; errors next to fields;
correct `type`/`inputmode`; never disable zoom; gesture alternatives; never
`transition: all` (kept in spirit in the motion section only as a review
habit, then cut for length); autoplaying motion over 5 s needs controls.

## What was dropped and why

- Source 1's "evidence-led audit workflow": instructs running Lighthouse via
  a Chrome DevTools MCP, `npx lighthouse`, and `npm install -g
  @axe-core/cli`. Dropped: the skill must not tell an agent to fetch,
  install or run anything; replaced with "use the host's smoke tooling".
- Source 1's POUR/levels tables, media captions/transcripts (out of scope
  for the target UI; could be re-added), timing JS, consistent help,
  redundant entry, accessible authentication, screen-reader shortcut table,
  testing-tool links, ARIA tabs markup (pointed at the APG pattern instead),
  JS focus-trap code (prefer `<dialog>`; framework-neutral), the
  `showNotification` helper, and the cross-link to `../web-quality-audit`.
- Source 2's non-accessibility rules (typography, performance, hydration,
  i18n, copywriting, theming, safe areas, layout, Vercel-specific
  preferences), its file:line output format and `$ARGUMENTS` command shape.
- Source 2 "placeholders end with an ellipsis", "autocomplete=off on
  non-auth fields": style preferences, and the latter can conflict with
  1.3.5 on personal-data fields.
- Source 2 README "Prefer APCA over WCAG 2": APCA is not a WCAG 2.2
  conformance measure; the skill uses WCAG 2 ratios.

## Licence of SKILL.md

Both upstreams are MIT. SKILL.md is a substantially restated derivative and
may be redistributed under MIT (or the library's own licence, provided the
upstream notices travel with it). Because short fragments may be considered
copied, ship this notice with the skill (LICENSE-upstream.txt holds the
full texts):

```
Portions of this skill are adapted from:
- addyosmani/web-quality-skills (skills/accessibility), commit afa8da9,
  Copyright (c) 2026 Addy Osmani, MIT License.
- vercel-labs/web-interface-guidelines (command.md, README.md), commit 434b7f9,
  Copyright (c) 2025 Vercel Labs, MIT License.
The full MIT permission notices are in LICENSE-upstream.txt.
```

## Corrections

Each item was checked against the primary document named.

1. Large-text threshold. Source 1 says "large text (>= 18px / >= 14px
   bold)". Wrong: it is 18pt (about 24 CSS px) or 14pt bold (about 18.5
   CSS px). Corrected.
   https://www.w3.org/TR/WCAG22/#dfn-large-scale and
   https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html
2. Contrast rounding. Not stated upstream; added that ratios are not
   rounded (4.499:1 fails). Same Understanding page.
3. Non-text contrast "AAA enhanced 3:1" (source 1 table). There is no AAA
   non-text contrast criterion; 1.4.11 is AA. Removed the AAA column entry.
   https://www.w3.org/TR/WCAG22/#non-text-contrast
4. 2.5.8 exceptions. Source 1 paraphrases the spacing exception loosely
   ("a 24px circle centered on the bounding box does not overlap another
   target") and omits Equivalent and Essential. Restated per spec: the
   circle must not intersect another target or another undersized
   target's circle; listed all five exceptions.
   https://www.w3.org/TR/WCAG22/#target-size-minimum
5. 44px on mobile. Source 2 README: "On mobile, the minimum size is 44px."
   Not a WCAG AA requirement; 44x44 is 2.5.5, Level AAA. Restated as AAA /
   preference. https://www.w3.org/TR/WCAG22/#target-size-enhanced
6. Viewport `maximum-scale=1`. Source 2 README offers it as an alternative
   to 16px inputs, contradicting its own "never disable zoom". Removed;
   the skill forbids it under 1.4.4.
   https://www.w3.org/TR/WCAG22/#resize-text
7. Native `<dialog>` "handles focus trapping automatically" (source 1).
   Overstated: `showModal()` makes the rest of the page inert and Escape
   closes it; MDN does not describe it as a Tab trap, and return of focus
   to the opener is not described there either. Restated as inert +
   Escape, with focus-on-open and return-to-opener as author duties.
   https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/dialog
8. Dialog name. Added: a dialog must have an accessible name (WAI-ARIA
   1.2, dialog role, "Authors MUST provide an accessible name").
   https://www.w3.org/TR/wai-aria-1.2/#dialog
9. Live region timing. Source 1's error pattern nests `role="alert"`
   inside an `aria-live="polite"` wrapper rendered with the error already
   present, and focuses a non-focusable summary. Dropped; replaced with
   the documented rule that the region must exist before its content
   changes. https://developer.mozilla.org/en-US/docs/Web/Accessibility/ARIA/Guides/Live_regions
10. Implicit live values. Confirmed `status` = polite/atomic true and
    `alert` = assertive/atomic true; source 1's
    `role="alert" aria-live="assertive"` is redundant and MDN notes it can
    double-speak on iOS VoiceOver, so the skill uses the role alone.
    https://www.w3.org/TR/wai-aria-1.2/#status, https://www.w3.org/TR/wai-aria-1.2/#alert
11. 2.4.13 Focus Appearance described in source 1 as "not obscured".
    Wrong: 2.4.13 is about indicator size (2 CSS px perimeter) and 3:1
    change; obscuring is 2.4.11/2.4.12. Skill names 2.4.13 as AAA only.
    https://www.w3.org/TR/WCAG22/#focus-appearance
12. 2.4.11 technique. Source 1 uses `scroll-margin` on `:focus`; the
    Understanding doc lists CSS `scroll-padding` (technique C43). Skill
    uses `scroll-padding` on `html`.
    https://www.w3.org/WAI/WCAG22/Understanding/focus-not-obscured-minimum.html
13. 2.3.3 level. Confirmed AAA (source 1 correct); the skill says so and
    keeps reduced-motion as a baseline practice, not an AA claim.
    https://www.w3.org/TR/WCAG22/#animation-from-interactions
14. 2.3.2 description in source 1 omits "per second" (not used).
15. Reflow. Added the 400%-of-1280 equivalence and the two-dimensional
    exception (tables, maps, diagrams, games) with its limit (surrounding
    controls must reflow). https://www.w3.org/WAI/WCAG22/Understanding/reflow.html
16. Decorative `<img alt="" role="presentation">` (source 1): the role is
    redundant with `alt=""`; dropped.
17. Disabled controls exempt from 1.4.11 (inactive components): confirmed
    and stated. https://www.w3.org/TR/WCAG22/#non-text-contrast
18. 4.1.1 Parsing: confirmed obsolete/removed in 2.2; not mentioned in the
    skill. https://www.w3.org/TR/WCAG22/#parsing

Claims kept after checking (no change): 1.4.3 4.5:1 / 3:1 AA; 1.4.11 3:1
AA; 2.4.7 AA; 2.4.11 AA "entirely hidden"; 2.5.7 AA; 2.5.8 24x24 AA;
2.5.5 44x44 AAA; 1.4.10 320 CSS px AA; 1.4.13 AA; 1.3.5 AA; 3.3.1 A;
3.3.2 A; 3.3.3 AA; 4.1.2 A; 4.1.3 AA; 2.2.2 A (5 seconds); 2.1.1, 2.1.2,
2.1.4, 2.4.3, 2.5.1, 2.5.2, 2.5.3 A.

## Suspicious upstream content

No prompt injection or hidden instructions found. Items aimed at agents
beyond the subject, all excluded:

- addyosmani `skills/accessibility/SKILL.md`: tells the agent to run
  Lighthouse through a Chrome DevTools MCP server (`lighthouse_audit`,
  `take_snapshot`), `npx lighthouse <url>`, and `npm install @axe-core/cli
  -g` (a global package install from the network).
- vercel-labs `README.md`: tells the reader to run `npx skills add
  https://github.com/vercel-labs/agent-skills --skill ...` (runtime fetch
  and install), download `AGENTS.md` from raw.githubusercontent.com, and
  includes a hiring link. The repo also ships `install.sh` (not read beyond
  its name, not run).
- vercel-labs `command.md`: a slash-command template that interpolates
  `$ARGUMENTS` and prescribes an output format; harmless, not used.
- No telemetry or hooks found in the files read.

## QUALITY NOTE

The skill is a sound, compact AA checklist with levels and thresholds
verified against WCAG 2.2, ARIA 1.2 and MDN. Limits: it is a checklist,
not a pattern library; complex widgets (tabs, comboboxes, menus, grids)
are deferred to the ARIA Authoring Practices, which an agent may or may
not know well. Media (captions, transcripts), authentication (3.3.8) and
consistent help (3.2.6) were cut for length and scope; add them if the
host has video or sign-in flows the skill should cover. The 181-line body
is just over the ~180 target. Screen-reader behaviour notes (live region
timing, alert double-speak) vary by browser and AT and should be verified
on real devices, not only by reading.

## Specialist pass (2026-12-02)

Spot-checked against the W3C Understanding page for 1.4.3 (fetched): large
text "approximately 18.5px and 24px", and "4.499:1 would not meet" (no
rounding). Description sharpened; one blank line removed. No other change.

## Review fixes (2026-12-02)

- The target sentence now matches frontend-components: 24 by 24 CSS px
  (WCAG 2.2 AA, 2.5.8), 44 by 44 preferred on touch-first screens. Bullet
  re-wrapped; no other word changed.
