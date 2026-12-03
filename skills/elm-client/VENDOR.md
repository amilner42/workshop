# elm-client: sources

Drafted 2026-12-02. No prose is copied from any source. The `Status a` type
closely follows elm-spa-example (MIT), so its notice travels in
LICENSE-upstream.txt (added in the specialist pass). The other Elm snippets
were written for this skill. Nothing is fetched or
run when the skill is used.

## Sources read and what was restated

- **rtfeldman/elm-spa-example** @ cb32acd73c3d346d0064e7923049867d8ce67193,
  MIT. Read `README.md`, `src/Main.elm` in full, `src/Page/Article.elm`
  (model and init), `src/Loading.elm`. Took: Main as a page union with
  `Html.map`/`Cmd.map`, the explicit "message for the wrong page" branch,
  `Status a = Loading | LoadingSlowly | Loaded a | Failed` with a 500 ms
  slow threshold, opaque identifier modules (`Username`, `Slug`). Note: the
  repo is from 2018 and uses elm/http 1.x (`Http.send`), used in the skill as
  the example of a stale API.
- **Richard Feldman, "Tour of an open-source Elm SPA"** (dev.to, accessed
  2026-12-02): union types for ids instead of aliases, Route module owns URLs,
  ports and flags take `Value`. Restated.
- **Richard Feldman, "Making Impossible States Impossible"** (elm-conf 2016,
  youtube IcgmSRJHu_8) and **"Scaling Elm Apps"** (Elm Europe 2017):
  not watched; their content was taken from secondary sources: the Elm Radio
  episode "Scaling Elm Apps" (elm-radio.com, accessed 2026-12-02: split
  around a data type not a layer, prefer view functions to nested TEA,
  narrow types, "extensible records are useful to restrict arguments, not
  for data modeling", attributed there to Evan Czaplicki), and course and blog
  summaries. A specialist should watch the talks to confirm nuance.
- **Evan Czaplicki, "The Life of a File"** (Elm Europe 2017): via the same Elm
  Radio episode (grow a file, split when a type emerges). Not watched.
- **elm/json 1.1.4 docs** (docs.json, BSD-3-Clause): `maybe`, `field`,
  `nullable`, `oneOf`, `andThen`. The `maybe (field …)` behaviour (wrong type
  becomes `Nothing`) is shown in the package's own examples.
- **elm/html 1.0.1 docs**: `Html.Lazy` (reference equality), `Html.Keyed`
  (unique identifier per child). **Elm guide, "Html.Lazy"**
  (guide.elm-lang.org/optimization/lazy.html): structural equality for
  primitives, reference equality for records, lists, custom types.
- **elm/browser 1.0.2 docs**: `Browser.Navigation` names verified.
- **elm-explorations/test 2.2.1 docs**: `Test.Html.Query.fromHtml`,
  `Test.Html.Event.simulate`, `Event.click`, `Event.toResult`, `Expect.err`
  verified.
- **elm-review rule packages**, existence, version and exposed modules
  verified on package.elm-lang.org (search.json and each elm.json):
  lue-bird/elm-review-no-catch-all-for-specific-remaining-patterns 2.0.1 (MIT),
  jfmengels/elm-review-debug 1.0.8, jfmengels/elm-review-the-elm-architecture
  1.0.3, jfmengels/elm-review-unused 1.2.6 (BSD-3-Clause),
  sparksp/elm-review-ports 1.3.1 (MIT), noredink/elm-review-html-lazy 1.0.0
  (BSD-3-Clause). READMEs read for the ports, catch-all and html-lazy rules.
- **NoRedInk/noredink-ui** @ 5feb5bc1464181eab1ada30c96127285fb4d3818
  (BSD-3-Clause): PR template's "adding a feature must not require major API
  changes" informed the view-function advice.

## Quality notes

- Strong: decoders (checked against elm/json's own docs), Lazy/Keyed, the
  page-union structure, the enforcement list.
- Thin: the talks were summarised from secondary sources.
- (Superseded: compiled in the specialist pass below.) `Status`, `optionalField` and the test were checked by hand
  against the package docs above. `optionalField` assumes
  `import Json.Decode as Decode exposing (Decoder)`; the test assumes
  `Test.Html.Query as Query`, `Test.Html.Event as Event`, `Expect`, and the
  `Ui.Button` module from frontend-components.
- `Unknown String` for extensible enums is a judgement call, not a community
  standard; a specialist may prefer failing loudly everywhere.

## Specialist pass (2026-12-02)

- Compiled with Elm 0.19.1 in a scratch application (elm/core 1.0.5,
  elm/html 1.0.1, elm/json 1.1.4, elm/http 2.0.0, elm/browser 1.0.2, elm/url
  1.0.0, elm/virtual-dom 1.0.5; tests with elm-explorations/test 2.2.0 and
  elm-test 0.19.1-revision16): `Status`, `optionalField` and the
  loading-button test, unchanged, all elm-format 0.8.8 clean. Tests run and
  passed: `optionalField` gives the default for an absent field, fails on a
  wrong type and on `null`; `Decode.maybe (Decode.field "x" Decode.int)` turns
  a wrong type into `Ok Nothing`; `field "x" (nullable int)` fails when absent.
- Rule packages and module names confirmed from each package's docs.json and
  elm.json at its latest release (all `0.19.0 <= v < 0.20.0`):
  NoCatchAllForSpecificRemainingPatterns 2.0.1, NoDebug.Log /
  NoDebug.TodoOrToString 1.0.8, NoRecursiveUpdate 1.0.3, NoUnsafePorts 1.3.1,
  UseMemoizedLazyLambda (noredink/elm-review-html-lazy 1.0.0), NoUnused.* 1.2.6,
  avh4/elm-program-test 4.0.1. The skill now names the rule modules.
- Replaced the instruction to read docs on the package website with the local
  package cache (`~/.elm/0.19.1/packages/...` holds `docs.json` and source).
- Added `LICENSE-upstream.txt`: the `Status a` type follows elm-spa-example's
  `src/Page/Article.elm` almost exactly, so its MIT notice now travels.
