---
name: mocks-first
description: Use when a request changes how a screen looks or is laid out beyond a trivial tweak (a redesign, a new page or panel, a new chart, a moved control), before any build is briefed. Covers making mocks from the real app, offering choices in the thread, iterating, and checking the shipped result against real data. Not for a colour or copy fix the person already specified exactly.
---

# Mocks first

A build costs a build agent's time and a review; a mock costs minutes.
People know what they want when they see it, rarely before. So show it
first, let them pick, then build to the picked image.

## 1. Make mocks from the real thing

- Start from the real app where you can: a temporary local change to it,
  or a static page outside the product code styled with the host's real
  tokens, fonts and shared pieces (skill:frontend-components), made either
  way by a build agent on a scratch branch never merged to the trunk
  (skill:briefing-a-builder). The planning session never writes code, a
  mock included.
  A mock in another style lies about the result.
- Fill it with real-looking content at realistic extremes: the largest
  number a real account has, an empty state, a long name, a single item,
  many items.
- Capture each option at the host's required phone and desktop sizes, light
  and dark (the host's instructions name the sizes).
- Judge each option with skill:visual-hierarchy's glance tests first.
- Separate images, one per option and size. A long sheet of everything can
  be added, never instead: people zoom into one image on a phone.

## 2. Offer two or three real choices

- Make the options genuinely different (structure, not shades of the same
  layout). If only one makes sense, show one and say why.
- First image: a side-by-side comparison of the options at phone size.
- For each option, one line: what it is and what it costs (build size, what
  else must change, what it gives up).
- Say which you would pick and why, in one line. Then let the person pick.
- Say what the mock gets wrong or fakes: data that is invented, a state not
  drawn, an animation that is not shown, a piece that does not exist yet.

Post them in the thread as a grid, the variants by the pages: `bin/workshop
send --thread T --text "..." --cell "Calm modern|Pip counter=a.png" --cell
...` (or `--grid grid.json`; up to 24 images, a cell may be missing). The
person flips through one page across the variants, or one variant across
the pages, and always sees where they are. Name variants with words a
person will say back ("Calm modern", not "A"); keep the page names
identical across variants. A single image or two still go as `--image`.
Use `--reply` choices (up to four, each at most 40 characters) for the
options so a pick is one tap. A pick is a choice of design, not an
approval to ship.

## 3. Iterate in small rounds

- Change only what the person asked to change; repost the whole set so the
  current version is always one message.
- Try less text first; it is a default worth trying, not a rule. In the
  interface: one short sentence that lands, no explanation of how it works;
  mechanics live behind a tap. Cut words before adding any.
- When a person corrects a mock, say in one line what changed.
- Keep the rounds small and quick; three quick rounds beat one long one.

## 4. Then brief the build

- The chosen mock is the target: attach its images to the brief by path,
  with the person's words about it (skill:briefing-a-builder).
- Require as evidence the mock and the build side by side at the same sizes
  and schemes, and a short list of every difference with its reason.
- A difference nobody chose is a fault, not a detail.

## 5. After it ships, look at the real thing

Real data breaks designs that mocks did not. A chart that looked right on
invented numbers flattened to a line on a real account whose one value
dwarfed the rest. After the release:

- Open the live page with the heaviest real case you may read (the host's
  instructions say what you may read): the largest account, the longest
  list, the oldest data, at phone size.
- If it breaks, say so in the thread; do not wait to be told. The fix is a
  new change through the loop, with its own card (skill:the-loop).
- Say what you could not look at (an account you may not open, a size you
  did not try).

## Do not

- Build before the person has picked.
- Mock in a style or with pieces the app does not have.
- Send one long image only.
- Fill mocks with ideal data only.
- Put explanatory text in the interface to make a mock read well.
- Treat a pick, a reaction or "nice" as approval to ship.
