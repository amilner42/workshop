---
name: accessibility
description: Use when building or reviewing web UI markup, controls, focus, colour contrast, motion, forms or dialogs for accessibility (WCAG 2.2 AA). Not for backend, data or API work, or for native mobile apps.
---

# Accessibility for web UIs

Apply these checks to any HTML you write or review, in this order. Target
WCAG 2.2 Level AA; items marked AAA are optional unless the host asks for
them. Host specifics (colour tokens, the tooltip component, a component
gallery, browser smoke tooling) live in the host's instructions or
knowledge base: use those rather than inventing your own. Automated checks
find only part of the problems: if the host's smoke tooling has an
accessibility check, run it, then still do the keyboard and narrow-screen
checks by hand.

## 1. Semantics first

- Native element before ARIA: `<button>` for actions, `<a href>` for
  navigation, `<input>`, `<select>`, `<textarea>`, `<label>`, `<table>`,
  `<dialog>`, `<details>`. They bring focus, keyboard activation and role.
- A link that only runs script is a button; a button that changes the URL
  is a link (new-tab and middle-click must work).
- One `<h1>` per view, then `h2`..`h6` by structure, never skipping a level
  for size. Landmarks: `<header>`, `<nav>`, one `<main>`, `<footer>`;
  label repeated ones (`<nav aria-label="Main">`).
- Set `<html lang>` and a `<title>` naming the current view; in a
  single-page app update it on every route change (2.4.2, A).
- Do not convey meaning by colour alone (1.4.1, A): add text or a named icon.

## 2. Accessible names

- Every control has a name (4.1.2, A). Icon-only buttons get `aria-label`
  or visually hidden text; the icon gets `aria-hidden="true"`:
  `<button type="button" aria-label="Close"><svg aria-hidden="true">...</svg></button>`.
- The name contains the visible label text, ideally first (2.5.3, A): a
  button showing "Send" is not named "Submit".
- Meaningful `<img>` gets `alt` saying what it conveys; decorative ones
  `alt=""` (1.1.1, A). A meaningful inline SVG gets `role="img"` and
  `aria-label`; a decorative one `aria-hidden="true"`.
- Link text makes sense on its own or in its sentence; never "click here".

## 3. Keyboard

- Everything a pointer can do, the keyboard can do (2.1.1, A). Tab through
  the whole view; every control is reachable and activates.
- No keyboard trap (2.1.2, A): focus can always leave with Tab, Shift+Tab
  or Escape. Escape closes menus, popovers and dialogs and returns focus
  to the control that opened them.
- Focus order follows reading order (2.4.3, A): fix the DOM order. Only
  `tabindex="0"` (focusable) and `tabindex="-1"` (script-focusable).
- Composite widgets (tabs, menus, listboxes) follow the ARIA Authoring
  Practices keyboard pattern (one Tab stop, arrows inside); if you cannot
  build the full pattern, use simpler native controls.
- Single-key shortcuts can be turned off or remapped, or only act while
  their control has focus (2.1.4, A).

## 4. Visible, unobscured focus

- Every focusable element shows a visible indicator (2.4.7, AA). Style
  `:focus-visible`; use `:focus-within` for compound controls. The
  indicator contrasts 3:1 with adjacent colours (1.4.11, AA).

```css
:focus-visible { outline: 2px solid currentColor; outline-offset: 2px; }
html { scroll-padding-top: 4rem; scroll-padding-bottom: 4rem; }
```

- A focused element is never entirely hidden by sticky headers, footers,
  banners or overlays you wrote (2.4.11 Focus Not Obscured (Minimum), AA);
  reserve the space with `scroll-padding` as above.
- 2.4.12 (no part hidden) and 2.4.13 Focus Appearance are AAA.

## 5. Colour contrast

- Text 4.5:1 against its background (1.4.3, AA). Large text 3:1: at least
  18pt (about 24 CSS px) or 14pt bold (about 18.5 CSS px). Do not round:
  4.49:1 fails.
- UI components and meaningful graphics (input borders, icons, focus
  rings, chart marks, a toggle's on state): 3:1 against adjacent colours
  (1.4.11, AA). Inactive (disabled) controls are exempt.
- Check every state (hover, pressed, selected, error) in every theme.
  AAA (1.4.6) is 7:1 and 4.5:1.

## 6. Target size (phone first)

- Pointer targets are at least 24 by 24 CSS px (WCAG 2.2 AA, 2.5.8); prefer 44
  by 44 on touch-first screens. An undersized target passes if a 24 CSS px
  circle centred on it intersects no other target and no other undersized
  target's circle. Other exceptions: an equivalent passing control on the page,
  links inside a sentence, unmodified browser controls, essential presentation.
- 44x44 CSS px is 2.5.5 (AAA); prefer it for primary controls on phones.
- A checkbox or radio and its label share one hit target (wrap the input
  in the `<label>`); nothing that looks tappable is dead.

## 7. Forms and errors

- Every input has a visible `<label for>` or wrapping `<label>` (3.3.2,
  A). A placeholder is not a label.
- Link hints and errors with `aria-describedby`; mark the invalid field
  `aria-invalid="true"`. Describe errors in text next to the field
  (3.3.1, A) with the fix when known (3.3.3, AA). On submit, move focus to
  the first invalid field or an error summary.
- Personal-data fields carry an `autocomplete` token (1.3.5, AA): `email`,
  `name`, `tel`, `username`, `current-password`, `new-password`,
  `one-time-code`. Use the right `type` and `inputmode`.
- Never block paste or typing; validate and explain instead.

```html
<label for="email">Email</label>
<input id="email" name="email" type="email" autocomplete="email"
       aria-invalid="true" aria-describedby="email-hint email-err">
<p id="email-hint">We send the sign-in link here.</p>
<p id="email-err">Enter an address like name@example.com.</p>
```

## 8. Status messages and live regions

- Results, progress and errors that appear without moving focus are
  announced (4.1.3, AA): `role="status"` (implicit `aria-live="polite"`)
  for most, `role="alert"` (implicit assertive) only for urgent errors.
- The region is in the DOM, empty, before its text changes; one inserted
  together with its message is often not announced. Render it with the
  view and change only its text. Keep messages short.

## 9. Dialogs and overlays

- Prefer `<dialog>` opened with `showModal()`: the rest of the page becomes
  inert and Escape closes it. Name it (`aria-labelledby` its heading; a
  dialog requires a name). On open, focus the first sensible control (or
  the `autofocus` one); on close, return focus to the opener.
- A custom modal needs `role="dialog"`, `aria-modal="true"`, a name, focus
  kept inside, the background `inert`, and Escape to close.
- Content shown on hover or focus can be dismissed without moving pointer
  or focus, can itself be hovered, and stays until dismissed (1.4.13, AA).
  Keep essential information out of hover-only tips.

## 10. Motion

- Honour `prefers-reduced-motion: reduce`: drop or shorten non-essential
  movement and large transitions inside `@media (prefers-reduced-motion:
  reduce) { ... }`; a short fade may stay.
- Letting users disable interaction-triggered motion is 2.3.3 (AAA);
  honouring the preference is still the expected baseline.
- Motion, blinking or auto-updating that lasts over 5 seconds beside other
  content can be paused, stopped or hidden (2.2.2, A). Nothing flashes
  more than three times in any one second (2.3.1, A).

## 11. Zoom and reflow

- Never disable zoom (`user-scalable=no`, `maximum-scale=1`); text resizes
  to 200% without loss (1.4.4, AA).
- At 320 CSS px wide content reflows with no horizontal page scroll
  (1.4.10, AA). Data tables, maps, diagrams and game boards may scroll in
  two dimensions; the controls around them may not.
- No fixed heights that clip text when spacing is enlarged (1.4.12, AA);
  works in portrait and landscape (1.3.4, AA).

## 12. Dragging and gestures

- Anything done by dragging also works with single taps or clicks unless
  dragging is essential (2.5.7, AA): move buttons for a sortable list,
  tap-then-tap for a board, step buttons beside a slider.
- Pinch, swipe and path gestures have a single-pointer alternative
  (2.5.1, A); actions fire on release, not press (2.5.2, A).

## Do not

- Make a `div` or `span` clickable; use `<button>` or `<a href>`.
- Use a positive `tabindex`.
- Add ARIA where native works (`role="button"` on a `<button>`, a
  `role="checkbox"` div instead of `<input type="checkbox">`).
- Write `outline: none` without a visible `:focus-visible` replacement.
- Use `title` as a control's only name or as the tooltip: touch and
  keyboard users never see it. Use a visible label or the host's tooltip.
- Put `aria-hidden="true"` on anything focusable.

Visually hidden text: `position: absolute; width: 1px; height: 1px;
margin: -1px; padding: 0; overflow: hidden; clip: rect(0 0 0 0);
white-space: nowrap; border: 0;`.
