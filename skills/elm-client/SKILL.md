---
name: elm-client
description: Use when writing or changing Elm 0.19 client code (pages, update, decoders, ports, routing, elm-test tests) - state modelling, module structure, decoders that survive rolling deploys, APIs checked against the pinned package version. Not for markup or styling decisions (use skill:frontend-components) or non-Elm front ends.
---

# Elm client

Elm's compiler catches type errors, not wrong behaviour. No runtime exceptions
is not no bugs: a decoder that silently defaults, a catch-all branch that eats
a new case, or a layout that jumps all compile. The host's instructions name
its folders, page list and test commands; read them first.

## 1. Check the API, do not remember it

- Read `elm.json`. For every package you call, read that exact version's
  source or `docs.json` in the local Elm package cache
  (`~/.elm/0.19.1/packages/<author>/<name>/<version>/`). Remembered APIs
  are often from another major version (elm/http 1.x had `Http.send`; 2.x
  does not).
- Add no dependency without the host's say-so. Run `elm-format` (the host's
  version) on every file you touch, and the host's Elm typecheck and tests.

## 2. Where things live

- **Main** owns the URL, the page union and little else:
  `type Model = Home Home.Model | Settings Settings.Model | NotFound Session`.
  Each page module exposes `Model, Msg, init, update, view` (and
  `subscriptions`); Main wraps with `Html.map`/`Cmd.map` and drops messages
  that arrive for a page no longer shown, in an explicit branch.
- **Shared state** (session, signed-in viewer, flags, time zone) lives once and
  is handed to pages; a page never keeps its own copy.
- **Modules grow around a type, not a layer.** Keep a growing module whole
  until a data type emerges, then move the type with its decoder, helpers and
  small views into its own module. No `Types.elm`, `Decoders.elm`,
  `Helpers.elm` buckets.
- **Markup for a role** lives in the host's shared view modules.
- **Not every widget needs its own Model/Msg.** Start with a view function
  taking data and message constructors (`{ onSelect : Item -> msg }`); give it
  state and an `update` only when it owns state the page should not see.

## 3. Make impossible states impossible

- A custom type, not booleans and Maybes that can disagree:

```elm
type Status a
    = Loading
    | LoadingSlowly
    | Loaded a
    | Failed Http.Error
```

  (`LoadingSlowly` after a short timer means a spinner appears only when a
  load is actually slow; reserve the loaded content's space while waiting.)
- Store a fact once and derive the rest; no `count` beside the list it counts.
- Opaque types for identifiers and validated values (`Username`, `Email`):
  expose the type without its constructor, plus a decoder and a `toString`;
  a function taking a `Username` cannot get a `Slug`.
- Narrow arguments: a function receives the few fields it needs (a small
  record, or an extensible record `{ a | name : String }` for arguments only),
  not the whole Model.

## 4. Messages and update

- Name messages for what happened: `ClickedSave`, `ChangedQuery String`,
  `GotProfile (Result Http.Error Profile)`; not `SetLoading True`.
- Each `update` branch stays a few lines: call a helper returning
  `( Model, Cmd Msg )`. Never call `update` recursively to "send" a message.
- Write every case out. A `_ ->` branch over your own custom type silently
  swallows the variant someone adds next month.

## 5. Decoders that survive a rolling deploy

During a deploy an old client meets a new server and a new client an old one.

- A field you add is optional on the client until every server sends it.
- Do not use `Decode.maybe (Decode.field "x" d)` for that: it also turns a
  present field of the wrong type into `Nothing`, hiding a real bug. Default
  only when the field is absent:

```elm
optionalField : String -> Decoder a -> a -> Decoder a
optionalField name decoder default =
    Decode.maybe (Decode.field name Decode.value)
        |> Decode.andThen
            (\present ->
                case present of
                    Just _ ->
                        Decode.field name decoder

                    Nothing ->
                        Decode.succeed default
            )
```

- `Decode.field "x" (Decode.nullable d)` means present and maybe null; it
  still fails when `x` is absent.
- An enum the server may extend: decode unknown strings to an explicit
  `Unknown String` variant where the screen can degrade, and fail loudly where
  a wrong guess would mislead.
- Decode against real payloads: fixtures the server's own tests produce, one
  decoder test per endpoint.

## 6. Ports

Only for what Elm cannot do (clipboard, storage, a third-party widget). Every
port carries `Json.Encode.Value` out and `Json.Decode.Value` in; decode in Elm
and handle the error branch. Few ports, tagged payloads
(`{ "tag": "copy", ... }`), one owner each on the JavaScript side.

## 7. Html.Lazy and Html.Keyed

- `lazy` skips work only when every argument is the same as last time:
  primitives by value, records, lists and custom types by reference. Pass a
  stored model field, not a record or list built in `view`, and do not build
  the function inline (a fresh lambda each render never matches). Measure
  before adding it.
- `Html.Keyed` key: a stable, unique id from the data, never the list index.
  Use it where items are inserted, removed or reordered and focus, input text
  or animation must follow the item.

## 8. Routing

One `Route` module owns the URL: a custom type, a `Url.Parser` parser and a
`toString`, tested round trip. Links are `href (Route.toString r)`; never
concatenate URL strings in pages. In `Browser.application`, an internal
`UrlRequest` becomes `Browser.Navigation.pushUrl`, an external one `load`.

## 9. Tests (elm-explorations/test)

Test what the compiler cannot see: decoders against fixtures, route
round trips (a fuzz test fits), the logic inside `update` helpers, and view
pieces' states, such as "a busy button has no click handler":

```elm
test "a loading button ignores clicks" <|
    \_ ->
        Button.view { label = "Save", onPress = Saved } [ Button.loading ]
            |> Query.fromHtml
            |> Event.simulate Event.click
            |> Event.toResult
            |> Expect.err
```

A whole flow across pages can be tested with avh4/elm-program-test if the host
uses it. A rule from the product's rulebook gets a test written from the rule,
not from the code.

## 10. Common agent mistakes

- An API recalled from another version; `_ ->` over your own type;
  `Maybe.withDefault` hiding a failure the user should see; `Debug.log` left
  in (`--optimize` refuses it); a decision the server owns re-made in the
  client; markup or `style` in a page instead of the shared view modules.

## 11. Enforcement worth having (elm-review)

Published rules for Elm 0.19 (package: rule module):
lue-bird/elm-review-no-catch-all-for-specific-remaining-patterns:
`NoCatchAllForSpecificRemainingPatterns`; jfmengels/elm-review-debug:
`NoDebug.Log`; jfmengels/elm-review-the-elm-architecture: `NoRecursiveUpdate`;
sparksp/elm-review-ports: `NoUnsafePorts`; noredink/elm-review-html-lazy:
`UseMemoizedLazyLambda`; jfmengels/elm-review-unused: `NoUnused.*`. Extend the
host's config; never suppress a new error to get green.
