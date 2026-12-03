---
name: visual-hierarchy
description: Use before designing or changing any screen, panel, list, form, empty state or navigation, and when reviewing one - decide what the eye hits first, the one primary action, which buttons are loud, what gets a box (rarely), and run the glance tests on your own screenshots. Not for picking an existing component (skill:frontend-components) or for accessibility rules (skill:accessibility).
---

# Visual hierarchy

A person glancing at a screen for one second must know where they are,
what is selected and what to do next. Hierarchy is what makes that true:
a ranked order the eye follows, set by a few deliberate choices and kept
quiet everywhere else. Most screens fail it by too many loud things, too
many boxes, and no clear first action. The host's own instructions,
tokens and pieces win over anything here (skill:frontend-components).

## 1. Decide before you lay anything out

Write two lines in the brief or the pull request, before any markup:

- **This screen is for:** one sentence (read a message, compare two plans,
  approve a request). If it needs two, it may be two screens.
- **Its primary action:** one verb phrase (Send, Save changes, Invite member),
  or "none: this screen is for reading".

Then rank what the eye should hit, in order, and design to that order:

1. Where am I: the title, or the selected place in the navigation.
2. The primary action, or the selected item.
3. The content the person came for.
4. Everything else: metadata, secondary actions, help.

If two things compete for rank 1 or 2, demote one.

## 2. Rank with few tools, used sparingly

The tools, from strongest: position (top and leading side first, the
order people read in), size, weight, contrast and colour, space around a
thing. Rules:

- One loud thing per region. Everything around it stays quiet: emphasis
  only works against calm.
- Three text levels, not five: a title, body, and quiet metadata. Two
  adjacent levels must differ enough to tell apart without reading them;
  if they are close, merge them.
- Prefer weight and space to colour; colour alone never carries meaning
  (it must survive greyscale, skill:accessibility).
- Raise something by quieting its neighbours before making it bigger.
- Alignment says "related"; indentation says "belongs to the item above".
  Use both on purpose, never by accident.

## 3. Buttons and calls to action

- **One primary per view** (a page, a dialog, a card's own actions). Most
  design systems agree; one public design system puts it: "Avoid using multiple default
  buttons on a single page. Having more than one main call to action
  reduces their impact, and makes it harder for users to know what to do
  next."
- **Never two filled buttons side by side.** The second is secondary
  (outlined or tonal) or tertiary (a text button).
- **Secondary only beside a primary.** In toolbars, lists and dense rows,
  repeated actions are quiet (icon or text buttons), or every row shouts.
- **Labels are verbs** naming the outcome ("Save changes", "Invite member"),
  never "OK", "Submit" or a noun alone; the same action keeps the same
  name through a flow.
- **Destructive is never the primary**, even when likely: people press the
  prominent button without reading it. Make it a quiet or danger-toned
  secondary, confirm it or offer undo, and never rely on red alone.
- **More than three actions:** keep the main one, put the rest in a menu.
  Many calls to action is a sign to simplify or split the screen first.
- **Placement is consistent** across the app (the host decides leading or
  trailing); the primary sits where attention already is: after the
  content it acts on, never far from it.
- Avoid disabled buttons where you can: say what is missing instead.

## 4. Whitespace first; a box only for a reason

Boxes are the most overused tool. A border, card, tinted panel or shadow
is a strong grouping cue: it overrides proximity, adds clutter, and
nested boxes make it impossible to tell which group wins.

- **Group with space and alignment first.** Related things sit closer to
  each other than to anything else; groups are separated by more space.
  Use the host's spacing scale with a clear rhythm (tight inside a group,
  generous between groups), never one gap everywhere.
- **A box must mean something specific**, and you should be able to say
  what: an input or a field; a message or a bubble; a code block; a thing
  awaiting a decision (a request to approve, a dialog); the selected row; a
  set of mixed items that each act as one unit. Decoration is not a
  reason.
- **Never a box inside a box.** If an inner group needs separating, use
  space, a heading or a hairline inside the outer one.
- **Never a small box around a line of metadata** (a date, a count, a
  name). Quiet text beside the thing it describes is enough.
- **Lists are rows, not cards**: rows separated by space or a hairline,
  the selected row marked. Cards suit mixed, browsable items, not a list
  people scan or compare.
- **Long-form text** (documentation, rendered Markdown, a long message)
  sits on the surface itself, set like a good document: a capped measure,
  generous line and paragraph spacing, real headings. Not inside a card.
- **Chips only for real tags and states** (a label, a filter, a status).
  Not for links, not for metadata, not for decoration.

## 5. Navigation, selection and nesting

- **"Where am I" has one consistent place** (the selected tab, the
  highlighted item, the title) and it is unmistakable at a glance: a
  subtle change is missed.
- **List and detail:** the list on one side, the picked item on the other,
  the selection highlighted in the list while its detail shows. On a
  narrow screen, one at a time, with a clear way back.
- **Never an empty column or pane.** If nothing is picked, the space says
  what goes there and offers the primary action, or the layout collapses.
- **Nested things look nested**: inside their parent's area, indented or
  aligned under it, never floating beside it as a peer.
- **The same control in the same place** across sections (back, the
  primary action, filters, settings): a person learns it once.
- **Progressive disclosure:** show what most people need; put the rest
  one step away. More than two levels of disclosure gets lost.
- The address reflects the state (the selected item, tab, filter), so a
  link or a reload lands on the same view.

## 6. Empty states

An empty state is the first thing a new person sees: it says what this
place is for, in one short sentence, and offers the primary action that
fills it ("Create your first project", not "No projects"). Never a blank area, never
a dead end; a second action, if any, is a quiet link.

## 7. Density and measure

- Body text at the host's body size (a 16px floor on the web); lines of
  about 45 to 75 characters, never past 80. Cap long text with a measure,
  not by boxing it.
- Align to the host's grid and edges: nothing placed by eye a few pixels
  off. Shared edges make a screen read as one design.
- Dense is fine when the rows are calm: hierarchy, not emptiness, makes a
  dense screen readable.

## 8. The glance tests: run them on your own screenshots

Take stills at the host's phone and wide sizes, light and dark, with
real-looking data (skill:mocks-first for the extremes), then:

- **One second:** look away, look for one second. Can you say where you
  are, what is selected and what to do? If not, the rank order failed.
- **Squint or blur:** blur the still. The primary element, then the
  secondary, then the major groups must still be visible in that order.
- **Greyscale:** view it in greys. Every emphasis, state and selection
  must survive without colour.
- **Count the loud things:** filled buttons, bold text, strong colour.
  More than one per region needs a reason.
- **Count the boxes on the screen; justify each or remove it.** Any box
  inside a box, or around a single line, goes.

## 9. Hand it over

Give the reviewer, with the change: the two lines from step 1 (what the
screen is for, its primary action); stills at phone and wide widths,
light and dark, with the primary action named; and which glance test
each still passed. A reviewer who cannot find the primary action in one
second has found a fault, not a taste difference.

## Checklist

- [ ] One sentence of purpose and one primary action, written down.
- [ ] A rank order, and the screen follows it.
- [ ] One filled button per view; destructive never primary; verb labels.
- [ ] Three text levels at most; nothing carried by colour alone.
- [ ] Grouping by space and alignment; every box justified; no box in a
      box; lists as rows; long text on the surface at a capped measure.
- [ ] "Where am I" and the selection unmistakable; no empty pane.
- [ ] The empty state says what it is and offers the action.
- [ ] One-second, squint and greyscale tests run on real stills.

## Where other skills win

- skill:frontend-components: which piece and token to use. Never invent a
  new button style to get emphasis; use the system's variants.
- skill:accessibility: contrast ratios, focus, target sizes, motion.
  Hierarchy never trades away a requirement there.
- skill:mocks-first: show options before building a layout change; use
  this skill to judge each option.
