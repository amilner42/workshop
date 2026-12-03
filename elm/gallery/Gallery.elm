module Gallery exposing (main)

{-| A dev-only gallery of the knowledge base's pieces (docs/client.md,
"The gallery"): each surface drawn by the real page (`Workshop.Page`,
`Workshop.Bell`) from fixture data, and every piece of `Workshop.Truth` in
each of its states. Never shipped to a host: it lives beside the harness,
is built by `bin/gallery`, and is opened from `elm/gallery/index.html`
(`?s=<surface>&scheme=light|dark`).

No request leaves it: the page's commands are dropped, so what it shows
is only the fixtures below.

-}

import Browser
import Html exposing (Html)
import Html.Attributes as A exposing (class)
import Time
import Workshop.Api as W exposing (Author(..), Message, Thread)
import Workshop.Bell as Bell
import Workshop.Config as Config exposing (Config)
import Workshop.Http as Api
import Workshop.Knowledge as Knowledge
import Workshop.Page as Page exposing (Msg(..))
import Workshop.Route as Route
import Workshop.Truth as T exposing (Truth)


type alias Flags =
    { surface : String }


main : Program Flags Flags ()
main =
    Browser.element
        { init = \flags -> ( flags, Cmd.none )
        , update = \_ model -> ( model, Cmd.none )
        , view = \flags -> Html.map (always ()) (surface flags.surface)
        , subscriptions = \_ -> Sub.none
        }



-- FIXTURES


now : Int
now =
    1795000000000


minute : Int
minute =
    60000


day : Int
day =
    86400000


config : Config
config =
    let
        d =
            Config.defaults
    in
    { d | csrf = "gallery" }


ann : W.Named
ann =
    { id = "u-ann", name = "Ann" }


bo : W.Named
bo =
    { id = "u-bo", name = "Bo" }


thread : Int -> String -> Thread
thread id title =
    { id = id, title = title, lastMessageMs = now - 10 * minute, lastMessageId = 1, unread = 0, status = Nothing, needsYou = False, preview = Nothing, archived = False, agent = Nothing, startedBy = Just ann.id, starterAgent = Nothing, messages = 4, releases = 0, participants = [ ann ], pinned = False }


threads : List Thread
threads =
    [ thread 305 "wrong-40" |> (\t -> { t | startedBy = Nothing, unread = 1, preview = Just { agent = False, authorId = Just bo.id, name = "Bo", text = "Cards stay two columns down to 360 now.", images = 0, card = Nothing } })
    , thread 7 "Recipe privacy" |> (\t -> { t | preview = Just { agent = True, authorId = Nothing, name = "Agent", text = "Got it. Three saved.", images = 0, card = Nothing } })
    , thread 8 "Short-phone layout" |> (\t -> { t | lastMessageMs = now - 40 * minute, preview = Just { agent = True, authorId = Nothing, name = "Agent", text = "Kept the main page full width on short phones.", images = 0, card = Nothing } })
    , thread 9 "Photo upload sizes" |> (\t -> { t | lastMessageMs = now - 3 * 60 * minute, preview = Just { agent = True, authorId = Nothing, name = "Agent", text = "Shipped", images = 0, card = Nothing } })
    , thread 10 "Weekly digest email" |> (\t -> { t | lastMessageMs = now - 5 * 60 * minute, needsYou = True, preview = Just { agent = True, authorId = Nothing, name = "Agent", text = "", images = 0, card = Just "pending" } })
    ]


listing : String -> String -> W.Listing
listing role me =
    { role = role, me = me, shortcuts = [ { label = "Status?", action = "send" }, { label = "What's ready?", action = "send" }, { label = "Show me stills", action = "send" } ], threads = threads, more = Nothing, people = [ ann, bo ], truthsOn = True }


truth : Int -> String -> List String -> Truth
truth id line tags =
    { id = id
    , line = line
    , useWhen = "changing a layout under 700px tall"
    , body = Nothing
    , state = "active"
    , tags = tags
    , pinned = False
    , author = { kind = "deployer", name = "Agent" }
    , confirmed = Nothing
    , reviewed = False
    , askedBy = Nothing
    , threadId = Just 7
    , createdAt = now - 4 * minute
    , confirmedAt = Nothing
    , confirmedBy = Nothing
    , replaces = Nothing
    , replacedBy = Nothing
    , endedAt = Nothing
    , retiredReason = Nothing
    , flags = []
    , reads = 0
    }


confirmed : Int -> String -> Truth -> Truth
confirmed days role t =
    { t | confirmed = Just { days = days, byRole = role }, reviewed = role == "owner", confirmedAt = Just (now - days * day), confirmedBy = Just { name = "Bo", role = role } }


aged : Int -> Truth -> Truth
aged days t =
    { t | createdAt = now - days * day }


read : Int -> Truth -> Truth
read n t =
    { t | reads = n }


builder : Truth -> Truth
builder t =
    { t | author = { kind = "builder", name = "Bo's agent" } }


message : Int -> Author -> String -> Int -> Message
message id author body at =
    { id = id, threadId = 7, kind = "text", author = author, body = body, replies = [], card = Nothing, images = [], at = at, clientRef = Nothing, aside = False, tags = [], reactions = [], refs = [], handoverRef = Nothing, truth = Nothing, cites = [] }


person : W.Named -> String -> Author
person p role =
    Person { id = p.id, name = p.name, role = Just role }


agent : Author
agent =
    Agent W.deployer


truthLine : Int -> Truth -> Int -> Message
truthLine id t at =
    let
        m =
            message id agent ("Saved: " ++ t.line) at
    in
    { m | kind = "truth", truth = Just t }


cite : Truth -> T.Cite
cite t =
    { id = t.id, line = t.line, state = t.state, author = t.author, createdAt = t.createdAt, confirmed = t.confirmed, reviewed = t.reviewed }


page : String -> String -> Thread -> List Message -> Maybe T.Correction -> W.ThreadPage
page role me t messages correction =
    { role = role, me = me, thread = t, shortcuts = (listing role me).shortcuts, messages = messages, more = False, people = [ ann, bo ], reactionKinds = [], correction = correction }



-- DRIVING THE PAGE


step : Page.Msg -> Page.Model -> Page.Model
step msg model =
    let
        ( next, _, _ ) =
            Page.update msg model
    in
    next


start : Route.Route -> String -> String -> Page.Model
start route role me =
    Page.init config route
        |> Tuple.first
        |> step (Tick (Time.millisToPosix now))
        |> step (GotListing (Ok (listing role me)))


opened : String -> String -> Thread -> List Message -> Maybe T.Correction -> Page.Model
opened role me t messages correction =
    start (Route.Thread t.id) role me
        |> step (GotThread (Ok (page role me t messages correction)))


withBar : Html msg -> Html msg -> Html msg
withBar bell content =
    Html.div [ class "g-frame" ]
        [ Html.nav [ class "g-bar" ] [ Html.span [ class "g-brand" ] [ Html.text "Host app" ], Html.span [ class "g-bar-end" ] [ bell ] ]
        , content
        ]


bareBell : Html msg
bareBell =
    Html.span [ class "ws-bell" ] []


shown : Page.Model -> Html ()
shown model =
    withBar bareBell (Html.map (always ()) (Page.view model))



-- THE SURFACES


bornThread : List Message
bornThread =
    [ message 1 (person ann "owner") "New recipes should be public. Drafts stay private until posted." (now - 12 * minute)
    , message 2 agent "Done: new recipes are public, drafts stay private." (now - 11 * minute)
    , truthLine 3 (truth 41 "Recipes are public by default." [ "recipes", "privacy" ] |> aged 0 |> (\t -> { t | createdAt = now - 4 * minute })) (now - 11 * minute)
    , message 4 (person ann "owner") "Also: short phones keep the main layout, and the gate runs every suite before a ship." (now - 2 * minute)
    , message 5 agent "Got it. Three saved." (now - minute)
    , truthLine 6 (truth 42 "Short phones keep the main layout." [ "ui", "phones" ] |> (\t -> { t | createdAt = now - 30000 })) (now - minute)
    , truthLine 7 (truth 43 "The gate command runs every suite." [ "deploy" ] |> (\t -> { t | createdAt = now - 30000 })) (now - minute)
    , truthLine 8 (truth 44 "Drafts stay private until posted." [ "recipes", "privacy" ] |> (\t -> { t | createdAt = now - 30000 })) (now - minute)
    ]


lineStates : List Message
lineStates =
    [ message 1 agent "Every state a saved truth can be in." (now - 20 * minute)
    , truthLine 2 (truth 51 "Unconfirmed: nobody has confirmed it yet." [ "ui" ]) (now - 20 * minute)
    , truthLine 3 (truth 52 "Confirmed by an owner nine days ago." [ "deploy" ] |> confirmed 9 "owner") (now - 20 * minute)
    , truthLine 4 (truth 53 "Written by someone's agent, not reviewed yet." [ "search" ] |> builder) (now - 20 * minute)
    , truthLine 5 (truth 54 "Recipe cards stack under 640px wide." [ "ui" ] |> (\t -> { t | state = "disputed" })) (now - 20 * minute)
    , truthLine 6 (truth 55 "Phones under 640px tall get no header." [ "ui" ] |> (\t -> { t | state = "replaced", replacedBy = Just 56 })) (now - 20 * minute)
    , truthLine 7 (truth 57 "Units convert to metric on save." [ "recipes" ] |> (\t -> { t | state = "retired" })) (now - 20 * minute)
    , truthLine 8 (truth 58 "Prices are stored in cents, a much longer line that wraps onto a second line on a phone." [ "area:billing" ] |> (\t -> { t | replaces = Just 12 })) (now - 20 * minute)
    ]


citedThread : List Message
citedThread =
    let
        used1 =
            message 2 agent "Looking at it on a 390 by 667 phone now." (now - 8 * minute)

        used2 =
            message 4 agent "Kept the main page full width on short phones. The photo stays on top; the steps no longer jump when the timer opens." (now - minute)
    in
    [ message 1 (person ann "owner") "The recipe page jumps on my small phone." (now - 11 * minute)
    , { used1 | cites = [ cite (truth 42 "Short phones keep the main layout." [] |> aged 2), cite (truth 61 "Nothing moves when a control changes." [] |> aged 40 |> confirmed 9 "owner") ] }
    , message 3 (person ann "owner") "Keep the photo on top." (now - 3 * minute)
    , { used2
        | cites =
            [ cite (truth 42 "Short phones keep the main layout." [] |> aged 2)
            , cite (truth 61 "Nothing moves when a control changes." [] |> aged 40 |> confirmed 9 "owner")
            , cite (truth 40 "Recipe cards stack under 640px wide." [] |> aged 12 |> (\t -> { t | state = "disputed" }))
            ]
      }
    ]


pinnedSet : List Truth
pinnedSet =
    [ "The gate command runs every suite."
    , "Ship only from the main branch."
    , "Recipes are public by default."
    , "Short phones keep the main layout."
    , "Nothing moves when a control changes."
    , "Colours come from tokens, never literals."
    , "Prices are stored in cents."
    , "Every page works signed out."
    ]
        |> List.indexedMap (\i line -> truth (70 + i) line [] |> (\t -> { t | pinned = True }))


strip : Bool -> String -> Page.Model
strip open role =
    start Route.Inbox role ann.id
        |> step (GotPinned (Ok pinnedSet))
        |> step NewThread
        |> (\m ->
                if open then
                    step ToggleStrip m

                else
                    m
           )


knowledgeTruths : List Truth
knowledgeTruths =
    [ truth 42 "Short phones keep the main layout." [ "ui", "phones" ] |> aged 2 |> read 9 |> (\t -> { t | pinned = True })
    , truth 43 "The gate command runs every suite." [ "deploy" ] |> aged 40 |> read 31 |> confirmed 9 "owner" |> (\t -> { t | pinned = True })
    , truth 41 "Recipes are public by default." [ "recipes", "privacy" ] |> aged 12 |> read 14 |> confirmed 3 "owner" |> (\t -> { t | pinned = True })
    , truth 44 "Drafts stay private until posted." [ "recipes", "privacy" ] |> aged 1 |> read 3 |> builder
    , truth 45 "Prices are stored in cents." [ "area:billing" ] |> aged 61 |> read 22 |> confirmed 30 "owner"
    , truth 46 "Images are resized on upload, never on read." [ "images" ] |> aged 18 |> read 7
    , truth 47 "Search ranks by saves, then by date." [ "search" ] |> aged 26 |> read 5 |> confirmed 26 "member"
    , truth 48 "Units stay as the author wrote them." [ "recipes" ] |> aged 33 |> read 4 |> confirmed 20 "owner"
    ]


tagsOf : List ( String, Int )
tagsOf =
    [ ( "area:billing", 1 ), ( "deploy", 1 ), ( "images", 1 ), ( "phones", 1 ), ( "privacy", 2 ), ( "recipes", 3 ), ( "search", 1 ), ( "ui", 1 ) ]


knowledge : Knowledge.Tab -> List Truth -> Page.Model
knowledge tab truths =
    let
        base =
            start Route.Knowledge "owner" ann.id

        ( picked, asked ) =
            if tab == Knowledge.Live then
                ( base, 1 )

            else
                ( step (KnowledgeMsg (Knowledge.PickTab tab)) base, 2 )
    in
    picked |> step (KnowledgeMsg (Knowledge.GotList asked (Ok { truths = truths, tags = tagsOf, more = Nothing })))


story : String -> String -> Truth -> Page.Model
story role me t =
    let
        s =
            { truth = t
            , history =
                [ truth 9 "Short phones switch to the compact layout." [] |> (\h -> { h | state = "replaced", createdAt = now - 49 * day, endedAt = Just (now - 2 * day), replacedBy = Just 17 })
                , truth 3 "Phones under 640px tall get no header." [] |> (\h -> { h | state = "replaced", createdAt = now - 90 * day, endedAt = Just (now - 49 * day), replacedBy = Just 9 })
                ]
            , historyMore = False
            , linksOut = [ { id = 61, note = Just "Changing a layout? Read this too.", by = "Agent", line = Just "Nothing moves when a control changes.", state = Just "active" } ]
            , linksIn = [ { id = 62, note = Nothing, by = "Agent", line = Just "Recipe cards keep the photo on top.", state = Just "active" } ]
            , citedIn = [ { threadId = 8, title = "Short-phone layout", at = now - day }, { threadId = 11, title = "Timer sheet", at = now - 3 * day } ]
            , alongside = [ { id = 63, line = "Colours come from tokens, never literals.", state = "active", count = 6 }, { id = 64, line = "Every page works signed out.", state = "active", count = 4 } ]
            , disputes = []
            }
    in
    start (Route.Truth t.id) role me
        |> step (KnowledgeMsg (Knowledge.GotStory t.id (Ok s)))


pageTruth : Truth
pageTruth =
    truth 17 "Short phones keep the main layout." [ "ui", "phones" ]
        |> aged 2
        |> read 9
        |> (\t ->
                { t
                    | pinned = True
                    , body = Just "Under 700px tall the header shrinks to 48px and the recipe card keeps its photo on top. Never switch to the compact layout for height alone."
                    , askedBy = Just "Ann"
                    , replaces = Just 9
                    , flags = [ { id = 1, by = "Bo's agent", reason = "The timer sheet still uses the compact layout under 700px.", at = now - 3 * 60 * minute } ]
                }
           )


correcting : String -> String -> Truth -> Maybe String -> Page.Model
correcting role me t outcome =
    let
        c =
            { truth = t
            , dispute = Just { id = 5, state = Maybe.withDefault "open" (Maybe.map (always "resolved") outcome), outcome = outcome, threadId = Just 305, openedKind = "user", openedId = Just bo.id, openedName = "Bo", reason = Just "Cards stay two columns down to 360 now.", at = now - minute, resolvedAt = Nothing }
            , linksOut = [ { id = 31, note = Nothing, by = "Agent", line = Just "Card grids switch to one column at 640px.", state = Just "active" } ]
            , linksIn = [ { id = 17, note = Nothing, by = "Agent", line = Just "Short phones keep the main layout.", state = Just "active" } ]
            }

        t305 =
            thread 305 "wrong-40" |> (\th -> { th | startedBy = Nothing })

        said =
            message 1 (person bo "member") "Cards stay two columns down to 360 now. Only the smallest phones stack." (now - minute)

        afterwards =
            case outcome of
                Just "replaced" ->
                    [ message 2 agent "Then: replace it with \"Recipe cards stack under 360px wide.\" Go?" (now - 50 * 1000)
                    , message 3 (person ann "owner") "Go" (now - 40 * 1000)
                    , message 4 agent "Done." (now - 30 * 1000)
                    , truthLine 5 (truth 212 "Recipe cards stack under 360px wide." [ "ui", "phones" ] |> (\n -> { n | replaces = Just 40, createdAt = now - 20 * 1000 })) (now - 20 * 1000)
                    ]

                _ ->
                    []
    in
    opened role me t305 ({ said | threadId = 305 } :: List.map (\m -> { m | threadId = 305 }) afterwards) (Just c)


disputedTruth : Truth
disputedTruth =
    truth 40 "Recipe cards stack under 640px wide." [ "ui" ] |> aged 12 |> read 4 |> (\t -> { t | state = "disputed", askedBy = Just "Bo", threadId = Just 8 })


asking : Maybe String -> Page.Model
asking refusal =
    opened "member" bo.id (thread 7 "Recipe privacy") bornThread Nothing
        |> step (Wrong "m6" 42)
        |> step (AskReason "It changed last week.")
        |> (\m ->
                case refusal of
                    Just words ->
                        m |> step AskSend |> step (Disputed (Err (Api.ApiError { code = "kept_recently", message = words })))

                    Nothing ->
                        m
           )


bellPanel : Html ()
bellPanel =
    let
        item kind line excerpt sub event unread ago =
            { kind = kind
            , subject = kind ++ "-" ++ line
            , line = line
            , sub = sub
            , path = "/workshop/t/305"
            , latestMs = now - ago
            , unread = unread
            , card = event == Just "card"
            , note = False
            , excerpt = excerpt
            , event =
                if event == Just "card" then
                    Nothing

                else
                    event
            }

        model =
            { config = config
            , open = True
            , unread = 1
            , entries =
                Bell.Ready
                    { items =
                        [ item "truth" "Bo says a truth is wrong" "Truth #40" "wrong-40" (Just "disputed") True minute
                        , item "truth" "A truth was corrected" "Truth #41" "wrong-41" (Just "resolved") False (2 * 60 * minute)
                        , item "truth" "Bo's agent flagged a truth" "Truth #17" "Short-phone layout" (Just "flagged") False (3 * 60 * minute)
                        , item "truth" "A pinned truth was replaced" "Truth #9" "Truths" (Just "pin_dropped") False (5 * 60 * minute)
                        , item "agent" "The agent asks to ship" "Weekly digest email: ship card" "Weekly digest email" (Just "card") False (6 * 60 * minute)
                        ]
                    , first = 5
                    , more = False
                    , older = False
                    }
            , asked = 0
            , now = now
            }
    in
    withBar (Html.map (always ()) (Bell.view model)) (Html.map (always ()) (Page.view (start Route.Inbox "owner" ann.id)))


surface : String -> Html ()
surface name =
    case name of
        "01b-born-line" ->
            shown (opened "owner" ann.id (thread 7 "Recipe privacy") bornThread Nothing)

        "01c-line-states" ->
            shown (opened "member" bo.id (thread 7 "Recipe privacy") lineStates Nothing)

        "02a-cited-collapsed" ->
            shown (opened "owner" ann.id (thread 8 "Short-phone layout") citedThread Nothing)

        "02b-cited-expanded" ->
            shown (opened "owner" ann.id (thread 8 "Short-phone layout") citedThread Nothing |> step (ToggleCites 4))

        "03a-always-read-collapsed" ->
            shown (strip False "owner")

        "03b-always-read-expanded" ->
            shown (strip True "owner")

        "03c-always-read-member" ->
            shown (strip True "member")

        "04a-knowledge-live" ->
            shown (knowledge Knowledge.Live knowledgeTruths)

        "04b-knowledge-verify" ->
            shown (knowledge Knowledge.Verify (List.sortBy (\t -> negate t.reads) knowledgeTruths))

        "04c-knowledge-unreviewed" ->
            shown (knowledge Knowledge.Unreviewed (List.map builder (List.take 3 knowledgeTruths) |> List.map (\t -> { t | confirmed = Nothing, reviewed = False })))

        "04d-knowledge-flagged" ->
            shown (knowledge Knowledge.Flagged [ disputedTruth, pageTruth ])

        "04e-knowledge-ended" ->
            shown (knowledge Knowledge.Ended [ truth 9 "Short phones switch to the compact layout." [ "ui" ] |> aged 49 |> (\t -> { t | state = "replaced", replacedBy = Just 17 }), truth 57 "Units convert to metric on save." [ "recipes" ] |> aged 80 |> (\t -> { t | state = "retired", retiredReason = Just "Authors keep their units." }) ])

        "04f-knowledge-empty" ->
            shown (knowledge Knowledge.Unreviewed [])

        "05-truth-page" ->
            shown (story "owner" ann.id pageTruth)

        "05b-truth-page-member" ->
            shown (story "member" bo.id (pageTruth |> (\t -> { t | flags = [] })))

        "05c-truth-page-ended" ->
            shown (story "member" bo.id (pageTruth |> (\t -> { t | state = "replaced", replacedBy = Just 212, endedAt = Just (now - day), pinned = False, flags = [] }) |> confirmed 9 "owner"))

        "06a-correction-open" ->
            shown (correcting "owner" ann.id disputedTruth Nothing)

        "06c-correction-disputer" ->
            shown (correcting "member" bo.id disputedTruth Nothing)

        "06d-correction-member" ->
            shown (correcting "member" "u-cy" disputedTruth Nothing)

        "06b-correction-resolved" ->
            shown (correcting "owner" ann.id { disputedTruth | state = "replaced", replacedBy = Just 212 } (Just "replaced"))

        "06e-correction-kept" ->
            shown (correcting "owner" ann.id { disputedTruth | state = "active" } (Just "kept"))

        "07a-dispute-ask" ->
            shown (asking Nothing)

        "07b-dispute-refused" ->
            shown (asking (Just "An owner kept this truth against your dispute; you may dispute it again in 7 days."))

        "08-bell" ->
            bellPanel

        "08-row" ->
            shown (start Route.Inbox "owner" ann.id)

        "09-switch-off" ->
            shown
                (Page.init config Route.Inbox
                    |> Tuple.first
                    |> step (Tick (Time.millisToPosix now))
                    |> step (GotListing (Ok (listing "owner" ann.id |> (\l -> { l | truthsOn = False }))))
                )

        _ ->
            Html.div [ class "g-index" ]
                [ Html.h1 [] [ Html.text "Knowledge pieces" ]
                , Html.p [] [ Html.text "Pick a surface from the list." ]
                ]
