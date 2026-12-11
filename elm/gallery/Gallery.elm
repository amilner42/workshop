module Gallery exposing (main)

{-| A dev-only gallery of the Docs surfaces (docs/client.md, "The
gallery"): each drawn by the real page (`Workshop.Page`) from fixture
data. Never shipped to a host: it lives beside the harness, is built by
`bin/gallery`, and is opened from `elm/gallery/index.html`
(`?s=<surface>&scheme=light|dark`).

No request leaves it: the page's commands are dropped, so what it shows
is only the fixtures below.

-}

import Browser
import Html exposing (Html)
import Html.Attributes exposing (class)
import Time
import Workshop.Config as Config exposing (Config)
import Workshop.DocsPane as Docs
import Workshop.Page as Page exposing (Msg(..))
import Workshop.Route as Route exposing (DocsAt(..))


type alias Flags =
    { surface : String }


type alias Model =
    { surface : String
    , page : Maybe Page.Model
    }


main : Program Flags Model Page.Msg
main =
    Browser.element
        { init = \flags -> ( { surface = flags.surface, page = surface flags.surface }, Cmd.none )
        , update = \msg model -> ( { model | page = Maybe.map (step msg) model.page }, Cmd.none )
        , view = view
        , subscriptions = \_ -> Sub.none
        }


view : Model -> Html Page.Msg
view model =
    case model.page of
        Just p ->
            Html.div [ class "g-frame" ]
                [ Html.nav [ class "g-bar" ] [ Html.span [ class "g-brand" ] [ Html.text "Host app" ], Html.span [ class "g-bar-end" ] [ Html.span [ class "ws-bell" ] [] ] ]
                , Page.view p
                ]

        Nothing ->
            Html.div [ class "g-index" ]
                [ Html.h1 [] [ Html.text "Docs" ]
                , Html.p [] [ Html.text "Pick a surface from the list." ]
                ]



-- FIXTURES


now : Int
now =
    1795000000000


minute : Int
minute =
    60000


config : Config
config =
    let
        d =
            Config.defaults
    in
    { d | csrf = "gallery" }


step : Page.Msg -> Page.Model -> Page.Model
step msg model =
    let
        ( next, _, _ ) =
            Page.update msg model
    in
    next


start : DocsAt -> Page.Model
start at =
    Page.init config (Route.Docs at)
        |> Tuple.first
        |> step (Tick (Time.millisToPosix now))
        |> step (GotListing (Ok { role = "owner", me = "u-ann", shortcuts = [], threads = [], more = Nothing, people = [], skills = 3 }))
        |> step (DocsMsg (Docs.GotTags (Ok tags)))
        |> step (DocsMsg (Docs.GotList 0 False (Ok ( items, Nothing, [] ))))


ann : Docs.By
ann =
    { kind = "user", name = "Ann" }


tags : List Docs.Tag
tags =
    [ { slug = "status:todo", description = "Not started.", color = "grey", position = Nothing, count = 3 }
    , { slug = "status:done", description = "Shipped or settled.", color = "green", position = Nothing, count = 2 }
    , { slug = "area:billing", description = "Invoices and plans.", color = "pink", position = Nothing, count = 2 }
    , { slug = "area:deploys", description = "How a change reaches production.", color = "ink", position = Nothing, count = 2 }
    , { slug = "decision", description = "A choice made, and why.", color = "blue", position = Nothing, count = 1 }
    , { slug = "runbook", description = "How to do a thing, step by step.", color = "violet", position = Nothing, count = 1 }
    ]


items : List Docs.Item
items =
    [ { slug = "orientation", title = "Orientation: how we work here", tags = [], version = 4, orientation = True, by = ann, atMs = now - 3 * 1440 * minute, matchedQuestions = [], snippets = [] }
    , { slug = "invoices-round-up", title = "Invoices round up to the cent, never down", tags = [ "status:done", "area:billing", "decision" ], version = 7, orientation = False, by = ann, atMs = now - 120 * minute, matchedQuestions = [], snippets = [] }
    , { slug = "deploy-runbook", title = "Deploy runbook", tags = [ "status:todo", "area:deploys", "runbook" ], version = 3, orientation = False, by = { kind = "builder", name = "Ann's agent" }, atMs = now - 300 * minute, matchedQuestions = [], snippets = [] }
    , { slug = "plan-limits", title = "Plan limits and what happens at the edge", tags = [ "status:todo", "area:billing" ], version = 2, orientation = False, by = { kind = "deployer", name = "The agent" }, atMs = now - 1440 * minute, matchedQuestions = [], snippets = [] }
    , { slug = "rolling-deploys", title = "Rolling deploys and expand-only migrations", tags = [ "status:done", "area:deploys" ], version = 5, orientation = False, by = ann, atMs = now - 2880 * minute, matchedQuestions = [], snippets = [] }
    ]


{-| A search's rows, as a server from 0.13.1 answers them: the matched
question first, snippets under the title, the matched words marked.
-}
found : List Docs.Item
found =
    [ { slug = "deploy-runbook", title = "Deploy runbook", tags = [ "status:todo", "area:deploys", "runbook" ], version = 3, orientation = False, by = { kind = "builder", name = "Ann's agent" }, atMs = now - 300 * minute, matchedQuestions = [ [ "Who can ", "approve", " a ", "deploy", "?" ] ], snippets = [ { heading = Just "Approving", parts = [ "An owner ", "approves", " a ", "deploy", " with one tap on its card; the agent checks the card by id before it ships, then spends it" ] } ] }
    , { slug = "rolling-deploys", title = "Rolling deploys and expand-only migrations", tags = [ "status:done", "area:deploys" ], version = 5, orientation = False, by = ann, atMs = now - 2880 * minute, matchedQuestions = [], snippets = [ { heading = Just "Before you ship", parts = [ "Every ", "deploy", " runs old and new code on the new schema for a minute, so a migration only adds" ] }, { heading = Nothing, parts = [ "An owner ", "approves", " the card; nobody else can" ] } ] }
    , { slug = "plan-limits", title = "Plan limits and what happens at the edge", tags = [ "status:todo", "area:billing" ], version = 2, orientation = False, by = { kind = "deployer", name = "The agent" }, atMs = now - 1440 * minute, matchedQuestions = [], snippets = [ { heading = Just "A very long heading that goes on well past the width of a phone screen", parts = [ "A plan change waits for the next ", "deploy", " window when it touches invoices that are already open and unpaid this month" ] } ] }
    ]


body : String
body =
    String.join "\n"
        [ "An invoice total is rounded up to the next cent, once, at the end. Nothing in between is rounded."
        , ""
        , "## Why"
        , ""
        , "- A customer is never charged less than the plan says."
        , "- Rounding once keeps a refund equal to the charge."
        , ""
        , "## The numbers"
        , ""
        , "| Plan | Monthly | Yearly |"
        , "|---|---|---|"
        , "| Small | 9.00 | 90.00 |"
        , "| Team | 29.00 | 290.00 |"
        , ""
        , "Change a price in `billing/plans.ex`, then add a line here."
        , ""
        , "```chart"
        , "query: invoices-by-day"
        , "draw: line"
        , "```"
        ]


doc : Int -> Docs.Doc
doc v =
    { slug = "invoices-round-up"
    , title = "Invoices round up to the cent, never down"
    , body = body
    , tags = [ "status:done", "area:billing", "decision" ]
    , version = v
    , latest = 7
    , orientation = False
    , deleted = False
    , why =
        if v == 7 then
            "Added the yearly prices, as decided in #212."

        else
            "Rewrote the numbers as a table, as three owners asked in #198."
    , by = ann
    , atMs = now - 120 * minute
    , questions = []
    , mentions = []
    , links = []
    }


onDoc : DocsAt -> Maybe Int -> Docs.Doc -> Page.Model
onDoc at v d =
    start at |> step (DocsMsg (Docs.GotDoc ( d.slug, v ) (Ok d)))


history : Docs.History
history =
    { slug = "invoices-round-up"
    , title = "Invoices round up to the cent, never down"
    , latest = 7
    , versions =
        List.map
            (\( v, why, by ) -> { version = v, deleted = False, why = why, by = by, atMs = now - (8 - v) * 300 * minute })
            [ ( 7, "Added the yearly prices, as decided in #212.", ann )
            , ( 6, "Corrected the Team price to 29.00 to match plans.ex after v61 shipped.", { kind = "deployer", name = "The agent" } )
            , ( 5, "Restored v3: the rewrite in v4 lost the decision quote.", ann )
            , ( 4, "Rewrote the numbers as a table, as three owners asked in #198 for one place to read the prices without opening the code.", { kind = "builder", name = "Bo's agent" } )
            , ( 3, "Typo.", { kind = "user", name = "Bo" } )
            , ( 2, "Linked the refunds doc.", ann )
            , ( 1, "A start.", ann )
            ]
    , more = Nothing
    }


orientationDoc : Docs.Doc
orientationDoc =
    { slug = "orientation"
    , title = "Orientation: how we work here"
    , body = "This is the first doc anyone reads here, person or agent.\n\n## How we work here\n\n1. Ask in a thread in the Inbox.\n2. The agent answers, shows mocks, builds on a branch.\n3. Only an owner's tap on Ship it sends a change live."
    , tags = []
    , version = 4
    , latest = 4
    , orientation = True
    , deleted = False
    , why = "Added the read-next links, as asked in #230."
    , by = ann
    , atMs = now - 3 * 1440 * minute
    , questions = []
    , mentions = []
    , links = []
    }


surface : String -> Maybe Page.Model
surface name =
    case name of
        "01-list" ->
            Just (start DocList)

        "02-doc" ->
            Just (onDoc (DocPage "invoices-round-up") Nothing (doc 7))

        "03-old-version" ->
            Just (onDoc (DocVersion "invoices-round-up" 4) (Just 4) (doc 4))

        "04-history" ->
            Just (start (DocHistory "invoices-round-up") |> step (DocsMsg (Docs.GotHistory "invoices-round-up" (Ok history))))

        "05-edit" ->
            Just (onDoc (DocEdit "invoices-round-up") Nothing (doc 7) |> step (DocsMsg (Docs.DraftWhy "Added the yearly prices, as decided in #212.")))

        "05b-edit-preview" ->
            Just (onDoc (DocEdit "invoices-round-up") Nothing (doc 7) |> step (DocsMsg (Docs.DraftPreview True)))

        "06-orientation" ->
            Just (onDoc (DocPage "orientation") Nothing orientationDoc)

        "07-tags" ->
            Just (start DocTags |> step (DocsMsg (Docs.PickTag { slug = "status:done", description = "Shipped or settled.", color = "green", position = Nothing, count = 2 })))

        "08-new" ->
            Just (start DocNew)

        "09-search" ->
            Just
                (start DocList
                    |> step (DocsMsg (Docs.Typed "who approves a deploy"))
                    |> step (DocsMsg (Docs.GotList 1 False (Ok ( found, Nothing, [] ))))
                )

        _ ->
            Nothing
