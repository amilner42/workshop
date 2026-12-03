---
name: frontend-components
description: Use before adding or changing a UI element (button, input, dialog, badge, card, menu, tooltip, layout block) in an app that has shared view modules, design tokens or a component gallery - find and reuse the existing piece, extend it with a variant, keep to the tokens, keep layouts still. Not for backend work or an app with no shared UI layer.
---

# Frontend components

The failure this prevents: a button with slightly different padding or hover, a
one-off modal, a literal colour, a row that jumps when a control changes. Each
comes from writing markup before looking. App specifics (paths, token names,
viewport sizes, the gallery) are in the host's instructions or knowledge base.
Do the steps in order. The examples are Elm; the rules hold for any front end.

## 1. Read the system first

Read the host's design-system doc and the gallery pieces near your need.
What is loud on a screen, and what gets a box, is skill:visual-hierarchy's.

## 2. Inventory: search before you write markup

Search the host's shared view modules and the gallery source three ways:

- **By role**: each shared module's `exposing` list; the raw element behind
  the role (`Html.button`, `Html.input`, `aria-modal`); synonyms
  (dialog/modal/sheet/popover, badge/chip/pill/tag, card/panel/tile).
- **By text**: grep a label you saw on screen that looks like what you need;
  the call site names the piece that drew it.
- **By token**: grep the CSS for the token the design needs; the rules using
  it belong to pieces that already look like this.

Write the result down before coding, and put it in the PR:

| Need | Found | Where | Decision (reuse / variant / compose / new) |
|---|---|---|---|

## 3. Decide, in this order

1. **Reuse as is** if an existing piece does the job with options it has. If
   what you would change is taste, not need, reuse it unchanged.
2. **Add a variant** to that piece when the role, anatomy and keyboard model
   are the same and it differs along a dimension the system already has
   (tone, emphasis, size, state, width). Once, in the piece, for everyone.
3. **Compose** shared pieces when the need is an arrangement (a dialog holding
   fields and a button row): layout only, no colours, radii or type of its
   own. Used in two places or more, it lives in the shared modules.
4. **A new shared piece** only for a new role, with semantics or a keyboard
   model no piece has. Born in the shared modules with steps 4 to 9 done.

Never a one-off inside a page or markup copied from another page. Split rather
than add a variant when the ARIA role or keyboard behaviour would differ.

## 4. Add a variant without forking

One module per piece. Required things (label, action) are arguments; optional
ones are a closed list of options. "`className` for layout, not styling":
callers get layout knobs (fill width) at most, never a class, style or `css`
escape hatch. That hatch is how forks start.
```elm
module Ui.Button exposing (Option, loading, secondary, view)

import Html exposing (Html)
import Html.Attributes as Attr
import Html.Events as Events


type Option
    = Option ({ secondary : Bool, busy : Bool } -> { secondary : Bool, busy : Bool })


secondary : Option
secondary =
    Option (\c -> { c | secondary = True })


loading : Option
loading =
    Option (\c -> { c | busy = True })


view : { label : String, onPress : msg } -> List Option -> Html msg
view { label, onPress } options =
    let
        c =
            List.foldl (\(Option f) acc -> f acc) { secondary = False, busy = False } options
    in
    Html.button
        (Attr.type_ "button"
            :: Attr.classList [ ( "ui-button", True ), ( "ui-button--secondary", c.secondary ) ]
            :: (if c.busy then
                    [ Attr.attribute "aria-disabled" "true", Attr.attribute "aria-busy" "true" ]

                else
                    [ Events.onClick onPress ]
               )
        )
        [ Html.span [ Attr.class "ui-button__label" ] [ Html.text label ]
        , Html.span [ Attr.class "ui-button__spinner", Attr.attribute "aria-hidden" "true" ] []
        ]
```

Use: `Button.view { label = "Save", onPress = Saved } [ Button.secondary ]`.
A new variant is one field, one option, one token-only class rule, one gallery
row. Busy drops the handler and keeps the label in the DOM (hidden with
`visibility` under `aria-busy="true"`), so the width holds.

## 5. Tokens only

- Colours, radii, shadows, type, spacing and control heights come from the
  host's semantic tokens, never a literal, a primitive palette step, or an
  arbitrary utility value (`bg-[#…]`, `p-[13px]`, `rounded-[7px]`).
- Theme a subtree by switching its scheme (the host's scheme attribute),
  never by redefining a token locally.
- Missing a token? Rule out a near-twin first. Then a semantic name for the
  role, defined where the host defines tokens, light and dark, contrast and
  doc updated in the same change.

## 6. Every interactive piece defines its states

Default, hover, focus-visible, pressed, disabled, loading, invalid, selected;
for containers, empty and overflowing. States change colour, shadow or opacity
through tokens, never size, and are decided in the piece, not in pages.

## 7. Accessibility lives in the piece, so pages cannot forget it

- Native element first; a link navigates, a button acts. The accessible name
  is a required argument (icon-only pieces take a label).
- A token focus ring on `:focus-visible`, never removed. Keyboard per the
  WAI-ARIA pattern for the role; dialogs take a title, trap focus, close on
  Escape, return focus to the trigger.
- Pointer targets are at least 24 by 24 CSS px (WCAG 2.2 AA, 2.5.8); prefer
  44 by 44 on touch-first screens.
- Disabled: `aria-disabled="true"` with no handler stays focusable and can
  explain itself; native `disabled` leaves the tab order. One rule per host.
- "Loading buttons show spinner and keep original label." Never colour alone.

## 8. Nothing moves when a control changes

- Fixed height per size step. Reserve width for the widest label a control can
  show (both labels in one grid cell, the inactive one `visibility: hidden`).
  Spinners overlay the label, never replace it.
- Same border width in every state (transparent when unused); focus by outline
  or shadow; no font-weight change on hover or selection.
- `tabular-nums` on changing numbers; a reserved slot for messages that
  appear; overlays float, never pushed into the flow; `scrollbar-gutter:
  stable` where scrolling can start; animate only `transform` and `opacity`.
- "Skeletons mirror final content to avoid layout shift."
- Check: in a browser test read the bounding boxes of the control and its
  neighbours, change the state, read again, assert equal; screenshot a few
  frames apart. CLS will not catch it: it ignores shifts within 500 ms of input.

## 9. Gallery, then evidence

- The gallery shows every variant times every state side by side (hover and
  focus forced by a preview attribute the piece's CSS also matches), plus long
  label, empty and error, light and dark. Not in the gallery, not done.
- Screenshots at the host's viewport sizes, light and dark; for a changed
  shared piece, before and after of two or three screens that use it.

## 10. Enforcement: extend it, never bypass it

The host should have these; add your piece or token to them:

- **No literals outside the token file**: a test or lint failing on `#hex`,
  `rgb(`, `hsl(`, `oklch(` in CSS outside the token file, and on arbitrary
  values or inline colour styles in view source.
- **Raw elements only in their shared module**: elm-review
  `NoFunctionOutsideOfModules.rule [ ( [ "Html.button" ], [ "Ui.Button" ] ), ( [ "Html.Attributes.title" ], [] ) ]`
  (exact module names, no wildcards; an empty list forbids it everywhere).
- **Old pieces contained**: mark them `@deprecated` with the replacement;
  elm-review `NoDeprecated` reports new callers.
- **Coverage and catalogues**: every exposed function of a shared module
  appears in the gallery source; where the host keeps a list (overlays,
  tokens, contrast pairs), the new entry lands in the same change.

Ratchets (ceilings, suppression files) only go down: never raise a ceiling,
suppress a new error, add an ignore entry or rename to dodge a rule. If a rule
blocks a real need, change the shared piece or ask.

Never restyle a shared piece from a page (extra classes, a wrapper, higher
specificity, `!important`, an outside `z-index`), and never add a second tooltip,
modal or CSS mechanism beside the host's one.
