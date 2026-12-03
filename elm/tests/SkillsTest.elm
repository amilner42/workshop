module SkillsTest exposing (suite)

{-| The library's skills, read only (docs/client.md, "Skills"): the third
tab's label in both states of truths, the Truths | Skills switch, the
list and its search, a skill's page, the addresses, and the small
Markdown reading that draws a skill as text, hostile input included.
-}

import Expect
import Html
import Html.Attributes
import Test exposing (Test, describe, test)
import Test.Html.Event as Event
import Test.Html.Query as Query
import Test.Html.Selector exposing (attribute, class, classes, id, tag, text)
import Time
import Url
import Workshop.Api as W
import Workshop.Config as Config exposing (Config)
import Workshop.Markdown as Md exposing (Block(..), Inline(..))
import Workshop.Page as Page exposing (Msg(..))
import Workshop.Releases as R
import Workshop.Route as Route
import Workshop.SkillsPane as Skills


suite : Test
suite =
    describe "Skills"
        [ addresses
        , tab
        , pane
        , markdown
        ]


config : Config
config =
    let
        d =
            Config.defaults
    in
    { d | csrf = "tok" }


listing : Bool -> Int -> W.Listing
listing truths skills =
    { role = "member", me = "u-bo", shortcuts = [], threads = [], more = Nothing, people = [], truthsOn = truths, skills = skills }


step : Page.Msg -> Page.Model -> Page.Model
step msg model =
    let
        ( next, _, _ ) =
            Page.update msg model
    in
    next


start : Route.Route -> Bool -> Int -> Page.Model
start route truths skills =
    Page.init config route
        |> Tuple.first
        |> step (Tick (Time.millisToPosix 1795000000000))
        |> step (GotListing (Ok (listing truths skills)))


html : Page.Model -> Query.Single Page.Msg
html model =
    Page.view model |> Query.fromHtml


summaries : List Skills.Summary
summaries =
    [ { name = "workshop-shipping", description = "Use when you are the deployer and a change is about to go live." }
    , { name = "workshop-the-loop", description = "Use at the start of any agent session." }
    , { name = "workshop-postgres-migrations", description = "Use when writing a migration that a rolling deploy survives." }
    ]


listed : Bool -> Page.Model
listed truths =
    start Route.Skills truths 3 |> step (SkillsMsg (Skills.GotList (Ok ( "0.7.0", summaries ))))


aSkill : Skills.Skill
aSkill =
    { name = "workshop-shipping"
    , description = "Use when you are the deployer."
    , body = "# Shipping\n\nShip with `bin/workshop approved`.\n\n- one\n- two"
    , references = []
    , sources = [ { file = "VENDOR.md", text = "# Vendor notes\n\nOriginal to this library." } ]
    }


paged : Page.Model
paged =
    start (Route.Skill "workshop-shipping") False 3
        |> step (SkillsMsg (Skills.GotSkill "workshop-shipping" (Ok ( "0.7.0", aSkill ))))


addresses : Test
addresses =
    describe "the addresses"
        [ test "the list and one skill, by its host name; anything else is no Workshop address" <|
            \_ ->
                Expect.all
                    [ \_ -> Route.fromPath "/workshop" "/workshop/skills" |> Expect.equal (Just Route.Skills)
                    , \_ -> Route.fromPath "/workshop" "/workshop/skills/workshop-the-loop" |> Expect.equal (Just (Route.Skill "workshop-the-loop"))
                    , \_ -> Route.fromPath "/workshop" "/workshop/skills/the-loop" |> Expect.equal Nothing
                    , \_ -> Route.fromPath "/workshop" "/workshop/skills/workshop-<b>" |> Expect.equal Nothing
                    , \_ -> Route.toPath "/workshop" (Route.Skill "workshop-the-loop") |> Expect.equal "/workshop/skills/workshop-the-loop"
                    , \_ -> Route.toPath "/workshop" (Route.Release "v58") |> Expect.equal "/workshop/releases?v=v58"
                    , \_ -> Url.fromString "https://app.example.com/workshop/releases?v=v58" |> Maybe.andThen (Route.fromUrl "/workshop") |> Expect.equal (Just (Route.Release "v58"))
                    , \_ -> Url.fromString "https://app.example.com/workshop/releases?v=<b>" |> Maybe.andThen (Route.fromUrl "/workshop") |> Expect.equal (Just Route.Releases)
                    ]
                    ()
        ]


tab : Test
tab =
    describe "the third tab"
        [ test "truths on: Knowledge; truths off with skills: Skills; neither: none" <|
            \_ ->
                Expect.all
                    [ \_ -> start Route.Inbox True 3 |> html |> Query.find [ id "ws-tab-knowledge" ] |> Query.has [ text "Knowledge" ]
                    , \_ -> start Route.Inbox True 3 |> html |> Query.findAll [ id "ws-tab-skills" ] |> Query.count (Expect.equal 0)
                    , \_ -> start Route.Inbox False 3 |> html |> Query.find [ id "ws-tab-skills" ] |> Query.has [ text "Skills", attribute (Html.Attributes.href "/workshop/skills") ]
                    , \_ -> start Route.Inbox False 3 |> html |> Query.findAll [ id "ws-tab-knowledge" ] |> Query.count (Expect.equal 0)
                    , \_ -> start Route.Inbox False 0 |> html |> Query.findAll [ class "ws-tab" ] |> Query.count (Expect.equal 2)
                    ]
                    ()
        , test "the live version rides in the Releases tab with the Skills tab too" <|
            \_ ->
                let
                    live =
                        { version = Just "v553", sha = Just (String.repeat 20 "a1"), shippedAt = Just 1, buildSha = Nothing, matches = False, unrecorded = False }

                    withVersion skills =
                        start Route.Inbox False skills |> step (GotReleases (Ok { live = live, releases = [], more = Nothing })) |> html
                in
                Expect.all
                    [ \_ -> withVersion 3 |> Query.find [ id "ws-ver" ] |> Query.has [ text "v553" ]
                    , \_ -> withVersion 0 |> Query.find [ id "ws-ver" ] |> Query.has [ text "v553" ]
                    ]
                    ()
        , test "the tab is selected on the skills addresses" <|
            \_ ->
                Expect.all
                    [ \_ -> listed False |> html |> Query.find [ id "ws-tab-skills" ] |> Query.has [ attribute (Html.Attributes.attribute "aria-selected" "true") ]
                    , \_ -> listed True |> html |> Query.find [ id "ws-tab-knowledge" ] |> Query.has [ attribute (Html.Attributes.attribute "aria-selected" "true") ]
                    ]
                    ()
        , test "nothing starts before the list says skills are shown; none shown, no pane" <|
            \_ ->
                Expect.all
                    [ \_ -> (Page.init config Route.Skills |> Tuple.first).skills |> Expect.equal Nothing
                    , \_ -> (start Route.Skills False 0).skills |> Expect.equal Nothing
                    , \_ -> (start Route.Skills False 3).skills |> Maybe.map .shown |> Expect.equal (Just Nothing)
                    , \_ -> (start (Route.Skill "workshop-shipping") True 3).skills |> Maybe.map .shown |> Expect.equal (Just (Just "workshop-shipping"))
                    ]
                    ()
        ]


pane : Test
pane =
    describe "the pane"
        [ test "truths on: a Truths | Skills switch over both sides, the current one marked; off: no switch" <|
            \_ ->
                let
                    switchOn model key =
                        model |> html |> Query.find [ id "ws-reads-switch" ] |> Query.find [ id key ] |> Query.has [ class "is-on", attribute (Html.Attributes.attribute "aria-current" "page") ]
                in
                Expect.all
                    [ \_ -> switchOn (listed True) "ws-reads-skills"
                    , \_ -> switchOn (start Route.Knowledge True 3) "ws-reads-truths"
                    , \_ -> listed True |> html |> Query.find [ id "ws-reads-truths" ] |> Query.has [ attribute (Html.Attributes.href "/workshop/knowledge") ]
                    , \_ -> listed False |> html |> Query.findAll [ id "ws-reads-switch" ] |> Query.count (Expect.equal 0)
                    ]
                    ()
        , test "the list: a row each, a link to its page, its name and what it is for; the note says whose copy agents load" <|
            \_ ->
                listed False
                    |> html
                    |> Expect.all
                        [ Query.findAll [ class "ws-sk-row" ] >> Query.count (Expect.equal 3)
                        , Query.find [ id "ws-sk-row-workshop-shipping" ] >> Query.has [ attribute (Html.Attributes.href "/workshop/skills/workshop-shipping"), text "workshop-shipping", text "Use when you are the deployer and a change is about to go live." ]
                        , Query.find [ id "ws-sk-note" ] >> Query.has [ text "From the library, version 0.7.0. The agents load this app's own copies." ]
                        ]
        , test "the search filters by name and what it is for, on the page" <|
            \_ ->
                Expect.all
                    [ \_ -> listed False |> step (SkillsMsg (Skills.Typed "rolling DEPLOY")) |> html |> Query.findAll [ class "ws-sk-row" ] |> Query.count (Expect.equal 1)
                    , \_ -> listed False |> step (SkillsMsg (Skills.Typed "loop")) |> html |> Query.has [ id "ws-sk-row-workshop-the-loop" ]
                    , \_ -> listed False |> step (SkillsMsg (Skills.Typed "nothing like it")) |> html |> Query.has [ id "ws-sk-none" ]
                    , \_ -> listed False |> html |> Query.find [ id "ws-sk-q" ] |> Event.simulate (Event.input "ship") |> Event.expect (SkillsMsg (Skills.Typed "ship"))
                    ]
                    ()
        , test "a skill's page: its name, what it is for, the version line, its text; sources folded until asked" <|
            \_ ->
                Expect.all
                    [ \m -> m |> html |> Query.find [ id "ws-sk-card" ] |> Query.has [ text "workshop-shipping", text "Use when you are the deployer." ]
                    , \m -> m |> html |> Query.find [ id "ws-sk-version" ] |> Query.has [ text "The library's text, version 0.7.0. The agents load this app's own copy; this app's own instructions win where they differ." ]
                    , \m -> m |> html |> Query.find [ id "ws-sk-body" ] |> Query.has [ tag "h2", text "Shipping", tag "code", text "bin/workshop approved", tag "ul" ]
                    , \m -> m |> html |> Query.findAll [ id "ws-sk-sources" ] |> Query.count (Expect.equal 0)
                    , \m -> m |> html |> Query.find [ id "ws-sk-sources-toggle" ] |> Query.has [ attribute (Html.Attributes.attribute "aria-expanded" "false"), text "Sources and licences" ]
                    , \m -> m |> step (SkillsMsg Skills.ToggleSources) |> html |> Query.find [ id "ws-sk-sources" ] |> Query.has [ text "VENDOR.md", text "Original to this library." ]
                    , \m -> m |> html |> Query.find [ id "ws-sk-back" ] |> Query.has [ attribute (Html.Attributes.href "/workshop/skills") ]
                    ]
                    paged
        ]


drawn : String -> Query.Single msg
drawn text =
    Html.div [] (Md.view text) |> Query.fromHtml


markdown : Test
markdown =
    describe "the Markdown reading"
        [ test "headings, paragraphs (lines joined), lists with their continuations, quotes" <|
            \_ ->
                Md.blocks "# One\n\nA line\nand its next.\n\n- first\n  goes on\n- second\n  - nested\n\n1. a\n2. b\n\n> said"
                    |> Expect.equal
                        [ Heading 1 "One"
                        , Paragraph "A line and its next."
                        , Items False [ ( 0, "first goes on" ), ( 0, "second" ), ( 1, "nested" ) ]
                        , Items True [ ( 0, "a" ), ( 0, "b" ) ]
                        , Quote "said"
                        ]
        , test "fenced code is kept as written, an unclosed fence to the end; a table is preformatted text" <|
            \_ ->
                Expect.all
                    [ \_ -> Md.blocks "```sql\nSELECT 1;\n  -- kept\n```\nafter" |> Expect.equal [ Code "SELECT 1;\n  -- kept", Paragraph "after" ]
                    , \_ -> Md.blocks "```\nno end\n# not a heading" |> Expect.equal [ Code "no end\n# not a heading" ]
                    , \_ -> Md.blocks "| a | b |\n|---|---|\n| 1 | 2 |" |> Expect.equal [ Table "| a | b |\n|---|---|\n| 1 | 2 |" ]
                    ]
                    ()
        , test "inline code with nested backticks, bold, and unclosed marks left as words" <|
            \_ ->
                Expect.all
                    [ \_ -> Md.inlines "run ``a ` b`` now" |> Expect.equal [ Words "run ", Mono "a ` b", Words " now" ]
                    , \_ -> Md.inlines "a `b` and **c**" |> Expect.equal [ Words "a ", Mono "b", Words " and ", Strong "c" ]
                    , \_ -> Md.inlines "half `open and **half" |> Expect.equal [ Words "half `open and **half" ]
                    ]
                    ()
        , test "raw HTML stays words; a link is its words and address as text, never an anchor, javascript: included" <|
            \_ ->
                let
                    hostile =
                        "<script>alert(1)</script> <b>bold</b> <img src=x onerror=alert(1)>\n\n[click](javascript:alert(1)) and [home](https://example.com)\n\n```\n<a href=\"javascript:x\">x</a>\n```"
                in
                Expect.all
                    [ \q -> q |> Query.findAll [ tag "script" ] |> Query.count (Expect.equal 0)
                    , \q -> q |> Query.findAll [ tag "b" ] |> Query.count (Expect.equal 0)
                    , \q -> q |> Query.findAll [ tag "img" ] |> Query.count (Expect.equal 0)
                    , \q -> q |> Query.findAll [ tag "a" ] |> Query.count (Expect.equal 0)
                    , \q -> q |> Query.has [ text "<script>alert(1)</script> <b>bold</b> <img src=x onerror=alert(1)>" ]
                    , \q -> q |> Query.has [ text "click (javascript:alert(1)) and home (https://example.com)" ]
                    , \q -> q |> Query.find [ tag "pre" ] |> Query.has [ text "<a href=\"javascript:x\">x</a>" ]
                    ]
                    (drawn hostile)
        , test "a very long line stays one paragraph or one code line, whole" <|
            \_ ->
                let
                    long =
                        String.repeat 5000 "x"
                in
                Expect.all
                    [ \_ -> Md.blocks long |> Expect.equal [ Paragraph long ]
                    , \_ -> Md.blocks ("```\n" ++ long ++ "\n```") |> Expect.equal [ Code long ]
                    , \_ -> drawn ("```\n" ++ long ++ "\n```") |> Query.find [ tag "pre" ] |> Query.has [ classes [ "ws-md-pre" ] ]
                    ]
                    ()
        ]
