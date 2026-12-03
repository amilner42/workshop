module KnowledgeTest exposing (suite)

{-| The people's interface for truths (docs/workshop.md, "Truths", "The
wire: people"; docs/client.md, "Knowledge"): what the wire carries, read
as it is and tolerated when a server lacks it or has truths off; a truth
born in a thread in each of its states; the truths an agent message used;
the "always read" strip; the Knowledge tab, its five lists and a truth's
page by role; a correction thread's header by viewer; "Wrong?" and the
server's refusals; the bell's truth entries; live changes; the routes.
-}

import Expect
import Html.Attributes
import Json.Decode as D
import Json.Encode as E
import Test exposing (Test, describe, test)
import Test.Html.Event as Event
import Test.Html.Query as Query
import Test.Html.Selector exposing (attribute, class, classes, id, tag, text)
import Time
import Workshop.Api as W exposing (Author(..), Message, Thread)
import Workshop.Bell as Bell
import Workshop.Config as Config exposing (Config)
import Workshop.Http as Api
import Workshop.Knowledge as Knowledge
import Workshop.Page as Page exposing (Msg(..))
import Workshop.Releases as R
import Workshop.Route as Route
import Workshop.Truth as T exposing (Truth)



-- FIXTURES


now : Int
now =
    1795000000000


config : Config
config =
    let
        d =
            Config.defaults
    in
    { d | csrf = "tok" }


ann : W.Named
ann =
    { id = "u-ann", name = "Ann" }


bo : W.Named
bo =
    { id = "u-bo", name = "Bo" }


thread : Int -> String -> Thread
thread id title =
    { id = id, title = title, lastMessageMs = now, lastMessageId = 1, unread = 0, status = Nothing, needsYou = False, preview = Nothing, archived = False, agent = Nothing, startedBy = Just ann.id, starterAgent = Nothing, messages = 1, releases = 0, participants = [], pinned = False, truthId = Nothing }


correctionThread : Thread
correctionThread =
    let
        t =
            thread 305 "wrong-40"
    in
    { t | startedBy = Nothing, truthId = Just 40 }


listing : String -> String -> Bool -> W.Listing
listing role me on =
    { role = role, me = me, shortcuts = [], threads = [ thread 7 "Recipe privacy", correctionThread ], more = Nothing, people = [ ann, bo ], truthsOn = on, skills = 0 }


truth : Int -> String -> Truth
truth id line =
    { id = id
    , line = line
    , useWhen = "changing a layout"
    , body = Nothing
    , state = "active"
    , tags = [ "ui" ]
    , pinned = False
    , author = { kind = "deployer", name = "Agent" }
    , confirmed = Nothing
    , reviewed = False
    , askedBy = Nothing
    , threadId = Just 7
    , createdAt = now - 4 * 60000
    , confirmedAt = Nothing
    , confirmedBy = Nothing
    , replaces = Nothing
    , replacedBy = Nothing
    , endedAt = Nothing
    , retiredReason = Nothing
    , flags = []
    , reads = 3
    , correctionThread = Nothing
    , may = Nothing
    }


{-| What the server's `may` says for these fixtures: an owner `u-ann`, a
member `u-bo` whose own agent is "Bo's agent".
-}
withMay : String -> String -> Truth -> Truth
withMay role me t =
    let
        isLive =
            t.state == "active"

        disputed =
            t.state == "disputed"
    in
    { t
        | may =
            Just
                { confirm = isLive && not (role == "member" && t.author.name == "Bo's agent" && me == bo.id)
                , dispute = isLive
                , dismiss = t.flags /= []
                , keep = disputed && role == "owner" && me /= bo.id
                , withdraw = disputed && me == bo.id
                , pin = role == "owner" && isLive && not t.pinned
                , unpin = role == "owner" && t.pinned
                , retire = role == "owner" && (isLive || disputed)
                }
    }


in_ : String -> Truth -> Truth
in_ state t =
    { t | state = state }


message : Int -> Author -> String -> Message
message id author body =
    { id = id, threadId = 7, kind = "text", author = author, body = body, replies = [], card = Nothing, images = [], at = now - 60000, clientRef = Nothing, aside = False, tags = [], reactions = [], refs = [], handoverRef = Nothing, truth = Nothing, cites = [] }


saved : Int -> Truth -> Message
saved id t =
    let
        m =
            message id (Agent W.deployer) ("Saved: " ++ t.line)
    in
    { m | kind = "truth", truth = Just t }


cite : Truth -> T.Cite
cite t =
    { id = t.id, line = t.line, state = t.state, author = t.author, createdAt = t.createdAt, confirmed = t.confirmed, reviewed = t.reviewed, confirmedAt = t.confirmedAt }


step : Page.Msg -> Page.Model -> Page.Model
step msg model =
    let
        ( next, _, _ ) =
            Page.update msg model
    in
    next


outOf : Page.Msg -> Page.Model -> Page.Out
outOf msg model =
    let
        ( _, _, out ) =
            Page.update msg model
    in
    out


start : Route.Route -> String -> String -> Bool -> Page.Model
start route role me on =
    Page.init config route
        |> Tuple.first
        |> step (Tick (Time.millisToPosix now))
        |> step (GotListing (Ok (listing role me on)))


opened : String -> String -> Thread -> List Message -> Maybe T.Correction -> Page.Model
opened role me t messages corr =
    start (Route.Thread t.id) role me True
        |> step (GotThread (Ok { role = role, me = me, thread = t, shortcuts = [], messages = messages, more = False, people = [ ann, bo ], reactionKinds = [], correction = corr }))


html : Page.Model -> Query.Single Page.Msg
html model =
    Page.view model |> Query.fromHtml


truthJson : List ( String, E.Value ) -> E.Value
truthJson extra =
    E.object
        ([ ( "id", E.int 41 )
         , ( "line", E.string "On phones under 700px tall the main page keeps its layout." )
         , ( "use_when", E.string "Use this when changing a page's layout under 700px tall." )
         , ( "body", E.null )
         , ( "state", E.string "active" )
         , ( "tags", E.list E.string [ "phones", "ui" ] )
         , ( "pinned", E.bool False )
         , ( "author", E.object [ ( "kind", E.string "builder" ), ( "agent_id", E.int 3 ), ( "name", E.string "Bo's agent" ) ] )
         , ( "confirmed", E.object [ ( "days", E.int 3 ), ( "by_role", E.string "member" ) ] )
         , ( "reviewed", E.bool False )
         , ( "asked_in", E.object [ ( "message_id", E.int 9 ), ( "by", E.object [ ( "id", E.string "u-ann" ), ( "name", E.string "Ann" ) ] ) ] )
         , ( "thread_id", E.int 212 )
         , ( "message_id", E.int 9031 )
         , ( "created_at_ms", E.int 1764633600000 )
         , ( "confirmed_at_ms", E.int 1764890000000 )
         , ( "confirmed_by", E.object [ ( "id", E.string "u-bo" ), ( "name", E.string "bo" ), ( "role", E.string "member" ) ] )
         , ( "replaces", E.int 17 )
         , ( "replaced_by", E.null )
         , ( "ended_at_ms", E.null )
         , ( "retired_reason", E.null )
         , ( "flags", E.list identity [ E.object [ ( "id", E.int 2 ), ( "by", E.object [ ( "kind", E.string "builder" ), ( "agent_id", E.int 3 ), ( "name", E.string "Bo's agent" ) ] ), ( "reason", E.string "Looks old." ), ( "at_ms", E.int 1 ) ] ] )
         , ( "reads", E.object [ ( "cites", E.int 9 ), ( "builder_cites", E.int 1 ), ( "gets", E.int 3 ), ( "finds", E.int 12 ), ( "boots", E.int 0 ) ] )
         ]
            ++ extra
        )


messageJson : List ( String, E.Value ) -> E.Value
messageJson extra =
    E.object
        ([ ( "id", E.int 5 )
         , ( "thread_id", E.int 7 )
         , ( "kind", E.string "truth" )
         , ( "author", E.object [ ( "kind", E.string "agent" ), ( "agent_id", E.null ), ( "name", E.string "Agent" ) ] )
         , ( "body", E.string "Saved: a line." )
         , ( "at_ms", E.int 1000 )
         ]
            ++ extra
        )


suite : Test
suite =
    describe "The knowledge base, for people"
        [ wire
        , bornLines
        , cited
        , strip
        , knowledgeTab
        , truthPage
        , correction
        , disputing
        , live
        , bell
        , routes
        , review
        , msgIds
        , layout
        , hierarchy
        ]



-- THE WIRE


wire : Test
wire =
    describe "the wire, read as it is"
        [ test "a fact: its words, author, confirmation, review, asker, flags' reasons and reads" <|
            \_ ->
                case D.decodeValue T.truthDecoder (truthJson []) of
                    Ok t ->
                        Expect.all
                            [ \_ -> t.author |> Expect.equal { kind = "builder", name = "Bo's agent" }
                            , \_ -> t.confirmed |> Expect.equal (Just { days = 3, byRole = "member" })
                            , \_ -> t.reviewed |> Expect.equal False
                            , \_ -> t.askedBy |> Expect.equal (Just "Ann")
                            , \_ -> t.flags |> List.map .reason |> Expect.equal [ "Looks old." ]
                            , \_ -> t.reads |> Expect.equal 24
                            , \_ -> t.replaces |> Expect.equal (Just 17)
                            , \_ -> t.confirmedBy |> Expect.equal (Just { name = "bo", role = "member" })
                            ]
                            ()

                    Err e ->
                        Expect.fail (D.errorToString e)
        , test "an agent's shape of flags (a count, never reasons) reads as none" <|
            \_ ->
                D.decodeValue T.truthDecoder (truthJson [ ( "flags", E.object [ ( "count", E.int 1 ), ( "by", E.list identity [] ) ] ) ])
                    |> Result.map .flags
                    |> Expect.equal (Ok [])
        , test "a message carries its fact and the facts it cites" <|
            \_ ->
                D.decodeValue W.messageDecoder
                    (messageJson
                        [ ( "truth", truthJson [] )
                        , ( "cites", E.list identity [ E.object [ ( "id", E.int 41 ), ( "line", E.string "L" ), ( "state", E.string "disputed" ), ( "author", E.object [ ( "kind", E.string "deployer" ), ( "agent_id", E.null ), ( "name", E.string "Agent" ) ] ), ( "created_at_ms", E.int 1 ), ( "confirmed_at_ms", E.null ), ( "confirmed", E.null ), ( "reviewed", E.bool False ) ] ] )
                        ]
                    )
                    |> Result.map (\m -> ( Maybe.map .id m.truth, List.map .state m.cites ))
                    |> Expect.equal (Ok ( Just 41, [ "disputed" ] ))
        , test "a server before facts (no fact, no cites) and one with them off (null, none) both read as nothing" <|
            \_ ->
                [ D.decodeValue W.messageDecoder (messageJson [])
                , D.decodeValue W.messageDecoder (messageJson [ ( "truth", E.null ), ( "cites", E.list identity [] ) ])
                ]
                    |> List.map (Result.map (\m -> ( m.truth == Nothing, m.cites )))
                    |> Expect.equal [ Ok ( True, [] ), Ok ( True, [] ) ]
        , test "a cite from a server before `confirmed` and `reviewed` still reads" <|
            \_ ->
                D.decodeValue T.citeDecoder (E.object [ ( "id", E.int 1 ), ( "line", E.string "L" ), ( "state", E.string "active" ), ( "author", E.object [ ( "kind", E.string "deployer" ), ( "name", E.string "Agent" ) ] ), ( "created_at_ms", E.int 1 ), ( "confirmed_at_ms", E.null ) ])
                    |> Result.map (\c -> ( c.confirmed, c.reviewed ))
                    |> Expect.equal (Ok ( Nothing, False ))
        , test "a correction: its fact, dispute (who opened it) and pointers" <|
            \_ ->
                D.decodeValue T.correctionDecoder
                    (E.object
                        [ ( "truth", truthJson [ ( "state", E.string "disputed" ) ] )
                        , ( "dispute", E.object [ ( "id", E.int 5 ), ( "state", E.string "open" ), ( "outcome", E.null ), ( "thread_id", E.int 305 ), ( "opened_by", E.object [ ( "kind", E.string "user" ), ( "id", E.string "u-bo" ), ( "name", E.string "Bo" ) ] ), ( "reason", E.string "Changed." ), ( "at_ms", E.int 1 ), ( "resolved_at_ms", E.null ) ] )
                        , ( "links_out", E.list identity [ E.object [ ( "id", E.int 31 ), ( "note", E.null ), ( "by", E.object [ ( "kind", E.string "deployer" ), ( "agent_id", E.null ), ( "name", E.string "Agent" ) ] ), ( "line", E.string "Grids." ), ( "state", E.string "active" ) ] ] )
                        , ( "links_in", E.list identity [] )
                        ]
                    )
                    |> Result.map (\c -> ( c.truth.state, Maybe.andThen .openedId c.dispute, List.map .line c.linksOut ))
                    |> Expect.equal (Ok ( "disputed", Just "u-bo", [ Just "Grids." ] ))
        , test "the list's switch: on, off, and absent (an older server) is off" <|
            \_ ->
                let
                    body extra =
                        E.object ([ ( "ok", E.bool True ), ( "role", E.string "owner" ), ( "me", E.string "u" ), ( "threads", E.list identity [] ) ] ++ extra) |> E.encode 0

                    read extra =
                        Api.parseBody W.listingDecoder (body extra) |> Result.map .truthsOn
                in
                [ read [ ( "truths", E.string "on" ) ], read [ ( "truths", E.string "off" ) ], read [] ]
                    |> Expect.equal [ Ok True, Ok False, Ok False ]
        , test "the bell reads a fact's event, and none from an older server" <|
            \_ ->
                let
                    item extra =
                        E.object ([ ( "kind", E.string "truth" ), ( "subject", E.string "truth-1" ), ( "line", E.string "Bo says a fact is wrong" ), ( "sub", E.string "wrong-4" ), ( "path", E.string "/workshop/t/9" ), ( "latest_ms", E.int 1 ), ( "unread", E.bool True ) ] ++ extra)
                in
                [ D.decodeValue Bell.itemDecoder (item [ ( "event", E.string "disputed" ) ]), D.decodeValue Bell.itemDecoder (item []) ]
                    |> List.map (Result.map .event)
                    |> Expect.equal [ Ok (Just "disputed"), Ok Nothing ]
        ]



-- A TRUTH BORN IN A THREAD


bornLines : Test
bornLines =
    let
        lineOf t =
            opened "member" bo.id (thread 7 "Recipe privacy") [ saved 5 t ] Nothing
                |> html
                |> Query.find [ id "ws-truth-5" ]
    in
    describe "a fact born in a thread"
        [ test "a line with a small mark, a link to its page, who wrote it, its tags, its age, unconfirmed, and Wrong?" <|
            \_ ->
                lineOf (truth 41 "Short phones keep the main layout.")
                    |> Expect.all
                        [ Query.has [ class "ws-truth-mark" ]
                        , Query.find [ class "ws-truth-line" ] >> Query.has [ text "Short phones keep the main layout.", attribute (Html.Attributes.href "/workshop/knowledge/41") ]
                        , Query.find [ class "ws-truth-meta" ] >> Query.has [ text "Saved", text "The agent", text "ui", text "4 min", text "unconfirmed" ]
                        , Query.find [ tag "button", class "ws-wrong" ] >> Query.has [ text "Wrong?" ]
                        , Query.hasNot [ class "is-struck" ]
                        ]
        , test "a builder's says whose and stays unreviewed until an owner confirms it, even confirmed by a member" <|
            \_ ->
                lineOf (truth 41 "L" |> (\t -> { t | author = { kind = "builder", name = "Kit's agent" }, confirmed = Just { days = 1, byRole = "member" } }))
                    |> Query.find [ class "ws-truth-meta" ]
                    |> Query.has [ text "Kit's agent", text "unreviewed" ]
        , test "confirmed" <|
            \_ ->
                lineOf (truth 41 "L" |> (\t -> { t | confirmed = Just { days = 2, byRole = "owner" }, reviewed = True }))
                    |> Query.find [ class "ws-truth-meta" ]
                    |> Query.has [ text "confirmed" ]
        , test "a successor says what it replaces" <|
            \_ ->
                lineOf (truth 41 "L" |> (\t -> { t | replaces = Just 17 }))
                    |> Query.find [ class "ws-truth-meta" ]
                    |> Query.has [ text "Replaces #17" ]
        , test "disputed: struck, no Wrong? (its room kept), and being corrected links to its correction thread" <|
            \_ ->
                lineOf (truth 40 "L" |> in_ "disputed")
                    |> Expect.all
                        [ Query.has [ class "is-struck" ]
                        , Query.find [ class "ws-wrong" ] >> Query.has [ class "is-room", tag "span" ]
                        , Query.find [ class "ws-truth-state" ] >> Query.has [ text "being corrected", attribute (Html.Attributes.href "/workshop/t/305") ]
                        ]
        , test "disputed with no correction thread the page knows: being corrected links to the fact's page" <|
            \_ ->
                lineOf (truth 99 "L" |> in_ "disputed")
                    |> Query.find [ class "ws-truth-state" ]
                    |> Query.has [ attribute (Html.Attributes.href "/workshop/knowledge/99") ]
        , test "replaced: struck, replaced by its successor (a link)" <|
            \_ ->
                lineOf (truth 41 "L" |> in_ "replaced" |> (\t -> { t | replacedBy = Just 212 }))
                    |> Expect.all
                        [ Query.has [ class "is-struck" ]
                        , Query.find [ class "ws-truth-state" ] >> Query.has [ text "replaced by #212", attribute (Html.Attributes.href "/workshop/knowledge/212") ]
                        ]
        , test "retired: struck, retired" <|
            \_ ->
                lineOf (truth 41 "L" |> in_ "retired")
                    |> Expect.all [ Query.has [ class "is-struck" ], Query.find [ class "ws-truth-state" ] >> Query.has [ text "retired" ] ]
        , test "its words are text: a tag and a thread reference in a fact are words, never chips" <|
            \_ ->
                lineOf (truth 41 "Ask @Bo about #7 <b>now</b>")
                    |> Expect.all
                        [ Query.find [ class "ws-truth-line" ] >> Query.has [ text "Ask @Bo about #7 <b>now</b>" ]
                        , Query.findAll [ class "ws-tag" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ class "ws-ref" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ tag "b" ] >> Query.count (Expect.equal 0)
                        ]
        , test "several in a row are rows of their own, never one author group" <|
            \_ ->
                Page.rows Time.utc now "u-bo" [ saved 5 (truth 41 "A"), saved 6 (truth 42 "B") ]
                    |> List.filterMap
                        (\r ->
                            case r of
                                Page.TruthLine m t ->
                                    Just ( m.id, t.id )

                                _ ->
                                    Nothing
                        )
                    |> Expect.equal [ ( 5, 41 ), ( 6, 42 ) ]
        , test "a fact line the server did not decorate (facts off, an older server) is its words, quietly" <|
            \_ ->
                let
                    m =
                        saved 5 (truth 41 "A")
                in
                Page.rows Time.utc now "u-bo" [ { m | truth = Nothing } ]
                    |> List.map
                        (\r ->
                            case r of
                                Page.Quiet q ->
                                    q.body

                                _ ->
                                    "other"
                        )
                    |> List.filter ((/=) "other")
                    |> Expect.equal [ "Saved: A" ]
        ]



-- CITED


cited : Test
cited =
    let
        used =
            let
                m =
                    message 4 (Agent W.deployer) "Kept the main page full width."
            in
            { m | cites = [ cite (truth 42 "Short phones keep the main layout."), cite (truth 61 "Nothing moves." |> (\t -> { t | confirmed = Just { days = 9, byRole = "owner" }, reviewed = True })), cite (truth 40 "Cards stack." |> in_ "disputed") ] }

        model =
            opened "owner" ann.id (thread 8 "Short-phone layout") [ used ] Nothing
    in
    describe "the facts an agent message used"
        [ test "collapsed: Used 3 facts · 1 being corrected, nothing listed" <|
            \_ ->
                html model
                    |> Expect.all
                        [ Query.find [ id "ws-cited-toggle-4" ] >> Query.has [ text "Used 3 facts", text " · 1 being corrected", attribute (Html.Attributes.attribute "aria-expanded" "false") ]
                        , Query.findAll [ id "ws-cited-4" ] >> Query.count (Expect.equal 0)
                        ]
        , test "a press opens it: a line each, age and state, Wrong? on the live ones, the disputed one struck" <|
            \_ ->
                html model
                    |> Query.find [ id "ws-cited-toggle-4" ]
                    |> Event.simulate Event.click
                    |> Event.expect (ToggleCites 4)
        , test "expanded" <|
            \_ ->
                step (ToggleCites 4) model
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-cited-toggle-4" ] >> Query.has [ attribute (Html.Attributes.attribute "aria-expanded" "true") ]
                        , Query.find [ id "ws-cited-4" ] >> Query.findAll [ class "ws-cited-item" ] >> Query.count (Expect.equal 3)
                        , Query.find [ id "ws-cited-4" ] >> Query.findAll [ tag "button", class "ws-wrong" ] >> Query.count (Expect.equal 2)
                        , Query.find [ id "ws-cited-4" ] >> Query.has [ text "unconfirmed", text "confirmed 9 d", text "being corrected" ]
                        , Query.find [ id "ws-cited-4" ] >> Query.findAll [ class "is-struck" ] >> Query.count (Expect.equal 1)
                        ]
        , test "one fact says fact" <|
            \_ ->
                let
                    m =
                        message 4 (Agent W.deployer) "x"
                in
                opened "owner" ann.id (thread 8 "S") [ { m | cites = [ cite (truth 42 "A") ] } ] Nothing
                    |> html
                    |> Query.find [ id "ws-cited-toggle-4" ]
                    |> Query.has [ text "Used 1 fact" ]
        ]



-- THE STRIP


strip : Test
strip =
    let
        pinned =
            [ truth 70 "The gate command runs every suite.", truth 71 "Ship only from the main branch." ]

        composing role on =
            start Route.Inbox role ann.id on
                |> step (GotPinned (Ok pinned))
                |> step NewThread
    in
    describe "the always-read strip over a new thread"
        [ test "collapsed: the agent reads N facts first" <|
            \_ ->
                composing "owner" True
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-strip-toggle" ] >> Query.has [ text "The agent reads 2 facts first", attribute (Html.Attributes.attribute "aria-expanded" "false") ]
                        , Query.findAll [ id "ws-strip-list" ] >> Query.count (Expect.equal 0)
                        ]
        , test "expanded, an owner: the lines, each with unpin" <|
            \_ ->
                composing "owner" True
                    |> step ToggleStrip
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-strip-list" ] >> Query.has [ text "The gate command runs every suite.", text "Ship only from the main branch." ]
                        , Query.find [ id "ws-unpin-70" ] >> Query.has [ attribute (Html.Attributes.attribute "aria-label" "Unpin The gate command runs every suite.") ]
                        ]
        , test "expanded, a member: the lines, no unpin" <|
            \_ ->
                composing "member" True
                    |> step ToggleStrip
                    |> html
                    |> Query.findAll [ class "ws-strip-unpin" ]
                    |> Query.count (Expect.equal 0)
        , test "an unpin answered leaves the strip" <|
            \_ ->
                composing "owner" True
                    |> step ToggleStrip
                    |> step (Unpin 70)
                    |> step (Unpinned (Ok (truth 70 "x")))
                    |> html
                    |> Query.find [ id "ws-strip-toggle" ]
                    |> Query.has [ text "The agent reads 1 fact first" ]
        , test "nothing pinned: no strip" <|
            \_ ->
                start Route.Inbox "owner" ann.id True
                    |> step NewThread
                    |> html
                    |> Query.findAll [ id "ws-strip" ]
                    |> Query.count (Expect.equal 0)
        , test "facts off: no strip, whatever was pinned" <|
            \_ ->
                composing "owner" False
                    |> html
                    |> Query.findAll [ id "ws-strip" ]
                    |> Query.count (Expect.equal 0)
        ]



-- THE KNOWLEDGE TAB


rowTruths : List Truth
rowTruths =
    [ truth 42 "Short phones keep the main layout." |> (\t -> { t | pinned = True })
    , truth 43 "The gate command runs every suite." |> (\t -> { t | confirmed = Just { days = 9, byRole = "owner" }, reviewed = True })
    , truth 44 "Drafts stay private." |> (\t -> { t | author = { kind = "builder", name = "Bo's agent" } })
    , truth 45 "Prices are stored in cents." |> (\t -> { t | confirmed = Just { days = 2, byRole = "member" } })
    ]


knowledgeOf : String -> String -> Page.Model
knowledgeOf role me =
    start Route.Knowledge role me True
        |> step (KnowledgeMsg (Knowledge.GotList 1 (Ok { truths = List.map (withMay role me) rowTruths, tags = [ ( "deploy", 1 ), ( "ui", 3 ) ], more = Just 50 })))


knowledgeTab : Test
knowledgeTab =
    describe "the Knowledge tab"
        [ test "beside Releases when facts are on, a link to /knowledge, selected there" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-tab-knowledge" ] >> Query.has [ attribute (Html.Attributes.href "/workshop/knowledge"), attribute (Html.Attributes.attribute "aria-selected" "true") ]
                        , Query.find [ id "ws-tab-inbox" ] >> Query.has [ attribute (Html.Attributes.attribute "aria-selected" "false") ]
                        ]
        , test "absent when facts are off, and the pane is not drawn" <|
            \_ ->
                start Route.Knowledge "owner" ann.id False
                    |> html
                    |> Expect.all
                        [ Query.findAll [ id "ws-tab-knowledge" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ id "ws-knowledge" ] >> Query.count (Expect.equal 0)
                        ]
        , test "the tablist's keys reach Knowledge, and wrap back to the Inbox" <|
            \_ ->
                let
                    releases =
                        start Route.Releases "owner" ann.id True
                in
                [ outOf (TabKey "ArrowRight") releases, outOf (TabKey "End") releases, outOf (TabKey "ArrowRight") (knowledgeOf "owner" ann.id) ]
                    |> Expect.equal [ Page.Go "/workshop/knowledge", Page.Go "/workshop/knowledge", Page.Go "/workshop" ]
        , test "the page's title" <|
            \_ ->
                Page.title (knowledgeOf "owner" ann.id) |> Expect.equal "Knowledge"
        , test "a search, the tags with All, the five lists, a row each with its tags, reads, age and standing" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-kn-q" ] >> Query.has [ attribute (Html.Attributes.placeholder "Search facts") ]
                        , Query.findAll [ class "ws-kn-tag" ] >> Query.count (Expect.equal 3)
                        , Query.findAll [ attribute (Html.Attributes.attribute "role" "tab"), class "ws-tab", tag "button" ] >> Query.count (Expect.equal 5)
                        , Query.find [ id "ws-kn-row-42" ] >> Query.has [ text "Short phones keep the main layout.", text "ui", text "read 3 · 4 min old · ", text "unconfirmed" ]
                        , Query.find [ id "ws-kn-row-42" ] >> Query.find [ class "ws-kn-line" ] >> Query.has [ attribute (Html.Attributes.href "/workshop/knowledge/42") ]
                        , Query.has [ id "ws-kn-more" ]
                        ]
        , test "an owner may confirm what no owner has: not an owner's review, yes a member's confirmation" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> html
                    |> Expect.all
                        [ Query.has [ id "ws-kn-confirm-42" ]
                        , Query.has [ id "ws-kn-confirm-44" ]
                        , Query.has [ id "ws-kn-confirm-45" ]
                        , Query.findAll [ id "ws-kn-confirm-43" ] >> Query.count (Expect.equal 0)
                        ]
        , test "a member: Confirm only where the server's may says (never their own agent's), and only while nobody has" <|
            \_ ->
                knowledgeOf "member" bo.id
                    |> html
                    |> Expect.all
                        [ Query.has [ id "ws-kn-confirm-42" ]
                        , Query.findAll [ id "ws-kn-confirm-44" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ id "ws-kn-confirm-45" ] >> Query.count (Expect.equal 0)
                        ]
        , test "a confirm answered: the row as the server says" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> step (KnowledgeMsg (Knowledge.Act 42 "confirm"))
                    |> step (KnowledgeMsg (Knowledge.Acted 42 (Ok (truth 42 "Short phones keep the main layout." |> withMay "owner" ann.id |> (\t -> { t | confirmed = Just { days = 0, byRole = "owner" }, reviewed = True, confirmedAt = Just now })))))
                    |> html
                    |> Expect.all
                        [ Query.findAll [ id "ws-kn-confirm-42" ] >> Query.count (Expect.equal 0)
                        , Query.find [ id "ws-kn-row-42" ] >> Query.has [ text "confirmed just now" ]
                        ]
        , test "a refused confirm is the server's sentence, on the row that was used" <|
            \_ ->
                knowledgeOf "member" bo.id
                    |> step (KnowledgeMsg (Knowledge.Act 42 "confirm"))
                    |> step (KnowledgeMsg (Knowledge.Acted 42 (Err (Api.ApiError { code = "own_agent", message = "Not your own agent's fact." }))))
                    |> html
                    |> Query.find [ id "ws-kn-row-42" ]
                    |> Query.find [ id "ws-kn-refused-42" ]
                    |> Query.has [ text "Not your own agent's fact." ]
        , test "each tab is its own list (its note), and a list asked before the tab changed is not drawn" <|
            \_ ->
                let
                    verify =
                        knowledgeOf "owner" ann.id |> step (KnowledgeMsg (Knowledge.PickTab Knowledge.Verify))
                in
                Expect.all
                    [ \m -> m |> html |> Query.find [ id "ws-kn-tab-verify" ] |> Query.has [ attribute (Html.Attributes.attribute "aria-selected" "true") ]
                    , \m -> m |> html |> Query.has [ text "Most read first. Confirm what still holds." ]
                    , \m -> m |> step (KnowledgeMsg (Knowledge.GotList 1 (Ok { truths = rowTruths, tags = [], more = Nothing }))) |> html |> Query.findAll [ class "ws-kn-row" ] |> Query.count (Expect.equal 0)
                    , \m -> m |> step (KnowledgeMsg (Knowledge.GotList 2 (Ok { truths = rowTruths, tags = [], more = Nothing }))) |> html |> Query.findAll [ tag "button", class "ws-wrong" ] |> Query.count (Expect.equal 4)
                    ]
                    verify
        , test "every tab's note and empty words" <|
            \_ ->
                [ ( Knowledge.Unreviewed, 2, "Nothing waits for an owner's review." ), ( Knowledge.Flagged, 2, "Nothing is disputed or flagged." ), ( Knowledge.Ended, 2, "No fact has ended yet." ) ]
                    |> List.map
                        (\( tab, n, words ) ->
                            knowledgeOf "owner" ann.id
                                |> step (KnowledgeMsg (Knowledge.PickTab tab))
                                |> step (KnowledgeMsg (Knowledge.GotList n (Ok { truths = [], tags = [], more = Nothing })))
                                |> html
                                |> Query.find [ id "ws-kn-empty" ]
                                |> Query.has [ text words ]
                        )
                    |> List.map (\e -> \_ -> e)
                    |> (\checks -> Expect.all checks ())
        , test "a list that fails says so with Retry" <|
            \_ ->
                start Route.Knowledge "owner" ann.id True
                    |> step (KnowledgeMsg (Knowledge.GotList 1 (Err Api.NetworkError)))
                    |> html
                    |> Query.find [ id "ws-kn-failed" ]
                    |> Query.has [ text "Lost the connection. Try again.", text "Retry" ]
        , test "the tabs' keys move along them" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> step (KnowledgeMsg (Knowledge.TabKey "End"))
                    |> html
                    |> Query.find [ id "ws-kn-tab-ended" ]
                    |> Query.has [ attribute (Html.Attributes.attribute "aria-selected" "true") ]
        ]



-- ONE TRUTH'S PAGE


storyOf : Truth -> T.Story
storyOf t =
    { truth = t
    , history = [ truth 9 "Short phones switch to the compact layout." |> in_ "replaced" |> (\h -> { h | endedAt = Just (now - 86400000) }) ]
    , historyMore = False
    , linksOut = [ { id = 61, note = Just "Read this too.", by = "Agent", line = Just "Nothing moves.", state = Just "active" } ]
    , linksIn = []
    , citedIn = [ { threadId = 8, title = "Short-phone layout", at = now } ]
    , alongside = []
    , disputes = [ { id = 2, state = "flagged", outcome = Nothing, threadId = Nothing, openedKind = "builder", openedId = Nothing, openedName = "Bo's agent", reason = Just "Looks old.", at = now, resolvedAt = Nothing } ]
    }


paged : String -> String -> Truth -> Page.Model
paged role me t =
    start (Route.Truth t.id) role me True
        |> step (KnowledgeMsg (Knowledge.GotStory t.id (Ok (storyOf (withMay role me t)))))


flagged : Truth
flagged =
    truth 17 "Short phones keep the main layout."
        |> (\t -> { t | pinned = True, body = Just "Under 700px tall the header shrinks.", askedBy = Just "Ann", replaces = Just 9, flags = [ { id = 2, by = "Bo's agent", reason = "Looks old.", at = now } ] })


truthPage : Test
truthPage =
    describe "one fact's page"
        [ test "its title and its back link to the list" <|
            \_ ->
                paged "owner" ann.id flagged
                    |> Expect.all
                        [ \m -> Page.title m |> Expect.equal "Fact #17"
                        , \m -> m |> html |> Query.find [ id "ws-kn-back" ] |> Query.has [ attribute (Html.Attributes.href "/workshop/knowledge") ]
                        ]
        , test "the line, use when, body, provenance (from, written by, asked in a message by, born, confirmed)" <|
            \_ ->
                paged "owner" ann.id flagged
                    |> html
                    |> Query.find [ id "ws-truth-card" ]
                    |> Query.has
                        [ text "Short phones keep the main layout."
                        , text "changing a layout"
                        , text "Under 700px tall the header shrinks."
                        , text "Recipe privacy"
                        , text "The agent"
                        , text "Asked in a message by"
                        , text "Ann"
                        , text "#9"
                        , text "Not yet"
                        , text "LIVE"
                        , text "Pinned"
                        ]
        , test "an owner: Confirm, Wrong?, Unpin (pinned), Retire" <|
            \_ ->
                paged "owner" ann.id flagged
                    |> html
                    |> Expect.all
                        (List.map (\i -> Query.has [ id i ]) [ "ws-truth-confirm", "ws-wrong-page-17", "ws-truth-unpin", "ws-truth-retire" ])
        , test "an owner, unpinned: Pin" <|
            \_ ->
                paged "owner" ann.id { flagged | pinned = False }
                    |> html
                    |> Query.has [ id "ws-truth-pin" ]
        , test "a member: Confirm and Wrong?, never Pin or Retire" <|
            \_ ->
                paged "member" bo.id flagged
                    |> html
                    |> Expect.all
                        [ Query.has [ id "ws-truth-confirm" ]
                        , Query.has [ id "ws-wrong-page-17" ]
                        , Query.findAll [ id "ws-truth-unpin" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ id "ws-truth-retire" ] >> Query.count (Expect.equal 0)
                        ]
        , test "flags with their reasons (people read them) and Dismiss" <|
            \_ ->
                paged "member" bo.id flagged
                    |> html
                    |> Query.find [ id "ws-truth-flags" ]
                    |> Query.has [ text "Bo's agent", text "Looks old.", text "Dismiss the flags" ]
        , test "history, pointers as sentences, cited in; alongside left out when the wire has none" <|
            \_ ->
                paged "member" bo.id flagged
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-truth-history" ] >> Query.has [ text "Short phones switch to the compact layout." ]
                        , Query.find [ id "ws-truth-see-also" ] >> Query.has [ text "Points to:", text "Nothing moves.", text " · Read this too." ]
                        , Query.find [ id "ws-truth-cited" ] >> Query.has [ text "Short-phone layout" ]
                        , Query.findAll [ id "ws-truth-alongside" ] >> Query.count (Expect.equal 0)
                        ]
        , test "a builder's says whether an owner has reviewed it" <|
            \_ ->
                paged "member" bo.id { flagged | author = { kind = "builder", name = "Kit's agent" } }
                    |> html
                    |> Query.has [ text "Unreviewed: read apart until an owner confirms it" ]
        , test "ended: struck, no actions but none to give, its end" <|
            \_ ->
                paged "owner" ann.id ({ flagged | flags = [], pinned = False } |> in_ "replaced" |> (\t -> { t | replacedBy = Just 212, endedAt = Just (now - 86400000) }))
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-truth-card" ] >> Query.has [ class "is-struck", text "REPLACED", text "#212" ]
                        , Query.findAll [ id "ws-wrong-page-17" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ id "ws-truth-retire" ] >> Query.count (Expect.equal 0)
                        ]
        , test "Retire asks for a reason inline, and says when it is missing" <|
            \_ ->
                paged "owner" ann.id flagged
                    |> step (KnowledgeMsg Knowledge.StartRetire)
                    |> step (KnowledgeMsg Knowledge.RetireSend)
                    |> html
                    |> Query.find [ id "ws-ask-retire" ]
                    |> Query.has [ text "Why does it end?", text "Say why it is retired." ]
        , test "a fact that is not there" <|
            \_ ->
                start (Route.Truth 999) "owner" ann.id True
                    |> step (KnowledgeMsg (Knowledge.GotStory 999 (Err (Api.ApiError { code = "not_found", message = "Not found." }))))
                    |> html
                    |> Query.find [ id "ws-truth-failed" ]
                    |> Query.has [ text "No fact with that number." ]
        ]



-- A CORRECTION THREAD


correctionOf : Maybe String -> String -> T.Correction
correctionOf outcome state =
    { truth = truth 40 "Recipe cards stack under 640px wide." |> in_ state |> (\t -> { t | replacedBy = Just 212, askedBy = Just "Bo" })
    , dispute = Just { id = 5, state = "open", outcome = outcome, threadId = Just 305, openedKind = "user", openedId = Just bo.id, openedName = "Bo", reason = Just "Changed.", at = now - 60000, resolvedAt = Nothing }
    , linksOut = [ { id = 31, note = Nothing, by = "Agent", line = Just "Card grids switch at 640px.", state = Just "active" } ]
    , linksIn = []
    }


inCorrection : String -> String -> T.Correction -> Page.Model
inCorrection role me c =
    opened role me correctionThread [ message 1 (Person { id = bo.id, name = "Bo", role = Just "member" }) "Changed." ] (Just { c | truth = withMay role me c.truth })


correction : Test
correction =
    let
        open =
            correctionOf Nothing "disputed"
    in
    describe "a correction thread's header"
        [ test "the fact struck, withheld from agents, who disputed it, where it came from, its pointers" <|
            \_ ->
                inCorrection "owner" ann.id open
                    |> html
                    |> Query.find [ id "ws-correction" ]
                    |> Query.has [ class "is-struck", text "Recipe cards stack under 640px wide.", text "Withheld from agents", text "Bo", text "asked in a message by Bo", text "Points to", text "Card grids switch at 640px." ]
        , test "an owner: Keep it" <|
            \_ ->
                inCorrection "owner" ann.id open |> html |> Query.find [ id "ws-keep" ] |> Query.has [ text "Keep it" ]
        , test "the person who disputed it: Withdraw (an owner's own dispute too)" <|
            \_ ->
                [ inCorrection "member" bo.id open, inCorrection "owner" bo.id open ]
                    |> List.map (\m -> m |> html |> Query.find [ id "ws-keep" ] |> Query.has [ text "Withdraw" ])
                    |> List.map (\e -> \_ -> e)
                    |> (\checks -> Expect.all checks ())
        , test "any other member: no button, a line on what happens" <|
            \_ ->
                inCorrection "member" "u-cy" open
                    |> html
                    |> Expect.all [ Query.findAll [ id "ws-keep" ] >> Query.count (Expect.equal 0), Query.has [ text "Say why below; the agent proposes the fix." ] ]
        , test "the composer invites the reason while it is open" <|
            \_ ->
                inCorrection "member" bo.id open |> html |> Query.find [ id "ws-input" ] |> Query.has [ attribute (Html.Attributes.placeholder "Say why, in your own words") ]
        , test "a correction thread keeps its name: no pencil, and is never moved" <|
            \_ ->
                inCorrection "owner" ann.id open
                    |> html
                    |> Expect.all [ Query.findAll [ id "ws-rename-open" ] >> Query.count (Expect.equal 0), Query.findAll [ id "ws-move" ] >> Query.count (Expect.equal 0) ]
        , test "a refused keep is the server's sentence; the button stays" <|
            \_ ->
                inCorrection "owner" ann.id open
                    |> step Keep
                    |> step (Kept (Err (Api.ApiError { code = "not_disputed", message = "That fact is not being disputed." })))
                    |> html
                    |> Expect.all [ Query.has [ text "That fact is not being disputed." ], Query.has [ id "ws-keep" ] ]
        , test "resolved: the stamp says how (replaced, retired, kept, withdrawn), and no button" <|
            \_ ->
                [ ( correctionOf (Just "replaced") "replaced", "Corrected: replaced by #212" )
                , ( correctionOf (Just "retired") "retired", "Corrected: retired" )
                , ( correctionOf (Just "kept") "active", "Kept: the fact stands" )
                , ( correctionOf (Just "withdrawn") "active", "Withdrawn: the fact stands" )
                ]
                    |> List.map
                        (\( c, words ) ->
                            inCorrection "owner" ann.id c
                                |> html
                                |> Expect.all [ Query.find [ id "ws-correction-stamp" ] >> Query.has [ text words ], Query.findAll [ id "ws-keep" ] >> Query.count (Expect.equal 0) ]
                        )
                    |> List.map (\e -> \_ -> e)
                    |> (\checks -> Expect.all checks ())
        , test "its row in the list says Correction" <|
            \_ ->
                start Route.Inbox "owner" ann.id True
                    |> html
                    |> Query.find [ class "is-correction" ]
                    |> Query.has [ text "Correction" ]
        , test "a person's thread titled like one is not one (it has a starter)" <|
            \_ ->
                Page.init config Route.Inbox
                    |> Tuple.first
                    |> step (GotListing (Ok { role = "owner", me = ann.id, shortcuts = [], threads = [ thread 9 "wrong-12" ], more = Nothing, people = [], truthsOn = True, skills = 0 }))
                    |> html
                    |> Query.findAll [ class "is-correction" ]
                    |> Query.count (Expect.equal 0)
        ]



-- DISPUTING


disputing : Test
disputing =
    let
        model =
            opened "member" bo.id (thread 7 "Recipe privacy") [ saved 6 (truth 42 "Short phones keep the main layout.") ] Nothing

        asking =
            step (Wrong "m6" 42) model
    in
    describe "Wrong?"
        [ test "a press asks for a short reason inline, under that line" <|
            \_ ->
                model
                    |> html
                    |> Query.find [ id "ws-truth-6" ]
                    |> Query.find [ class "ws-wrong" ]
                    |> Event.simulate Event.click
                    |> Event.expect (Wrong "m6" 42)
        , test "open: the reason's box, Dispute and Cancel, Wrong? expanded" <|
            \_ ->
                asking
                    |> html
                    |> Query.find [ id "ws-truth-6" ]
                    |> Expect.all
                        [ Query.find [ id "ws-ask-input-m6-42" ] >> Query.has [ attribute (Html.Attributes.placeholder "A short reason (optional)") ]
                        , Query.has [ text "Dispute", text "Cancel" ]
                        , Query.find [ class "ws-wrong" ] >> Query.has [ attribute (Html.Attributes.attribute "aria-expanded" "true") ]
                        ]
        , test "sent: busy (a second press sends nothing more), then the correction thread" <|
            \_ ->
                let
                    sent =
                        asking |> step (AskReason "It changed.") |> step AskSend
                in
                Expect.all
                    [ \m -> m |> html |> Query.find [ class "ws-ask-send" ] |> Query.has [ attribute (Html.Attributes.attribute "aria-disabled" "true") ]
                    , \m -> outOf (Disputed (Ok 305)) m |> Expect.equal (Page.Go "/workshop/t/305")
                    ]
                    sent
        , test "refused: the server's sentence, plainly, the box kept (ten a day; seven days after a keep)" <|
            \_ ->
                [ "Ten disputes a day at most.", "An owner kept this fact; you may dispute it again in 7 days." ]
                    |> List.map
                        (\words ->
                            asking
                                |> step AskSend
                                |> step (Disputed (Err (Api.ApiError { code = "dispute_budget", message = words })))
                                |> html
                                |> Query.find [ id "ws-ask-error-m6-42" ]
                                |> Query.has [ text words ]
                        )
                    |> List.map (\e -> \_ -> e)
                    |> (\checks -> Expect.all checks ())
        , test "Cancel closes it" <|
            \_ ->
                asking |> step AskCancel |> html |> Query.findAll [ class "ws-ask" ] |> Query.count (Expect.equal 0)
        , test "a fact shown twice opens where it was pressed only" <|
            \_ ->
                let
                    m =
                        message 7 (Agent W.deployer) "Used it."

                    both =
                        opened "member" bo.id (thread 7 "R") [ saved 6 (truth 42 "A"), { m | cites = [ cite (truth 42 "A") ] } ] Nothing
                            |> step (ToggleCites 7)
                            |> step (Wrong "c7" 42)
                            |> html
                in
                Expect.all
                    [ Query.find [ id "ws-truth-6" ] >> Query.findAll [ class "ws-ask" ] >> Query.count (Expect.equal 0)
                    , Query.find [ id "ws-cited-7" ] >> Query.findAll [ class "ws-ask" ] >> Query.count (Expect.equal 1)
                    ]
                    both
        , test "a reader with no role offers no Wrong?" <|
            \_ ->
                opened "" bo.id (thread 7 "R") [ saved 6 (truth 42 "A") ] Nothing
                    |> html
                    |> Query.findAll [ tag "button", class "ws-wrong" ]
                    |> Query.count (Expect.equal 0)
        , test "on a fact's page: open, sent, the correction thread" <|
            \_ ->
                let
                    ( _, _, out ) =
                        paged "member" bo.id flagged
                            |> step (KnowledgeMsg (Knowledge.Wrong "page" 17))
                            |> Page.update (KnowledgeMsg (Knowledge.Disputed (Ok 306)))
                in
                out |> Expect.equal (Page.Go "/workshop/t/306")
        ]



-- LIVE


live : Test
live =
    let
        model =
            opened "member" bo.id (thread 7 "Recipe privacy") [ saved 6 (truth 42 "A") ] Nothing

        lobby state =
            Incoming (E.object [ ( "type", E.string "activity" ), ( "payload", E.object [ ( "kind", E.string "truth" ), ( "id", E.int 42 ), ( "state", E.string state ), ( "pinned", E.bool False ) ] ) ])
    in
    describe "live"
        [ test "a dispute flips the line: struck, being corrected, no Wrong?" <|
            \_ ->
                step (lobby "disputed") model
                    |> html
                    |> Query.find [ id "ws-truth-6" ]
                    |> Expect.all [ Query.has [ class "is-struck", text "being corrected" ], Query.findAll [ tag "button", class "ws-wrong" ] >> Query.count (Expect.equal 0) ]
        , test "a fact saved in the open thread arrives as its line" <|
            \_ ->
                step
                    (Incoming
                        (E.object
                            [ ( "type", E.string "message" )
                            , ( "payload", messageJson [ ( "id", E.int 9 ), ( "truth", truthJson [ ( "id", E.int 50 ), ( "line", E.string "Fresh." ) ] ) ] )
                            ]
                        )
                    )
                    model
                    |> html
                    |> Query.find [ id "ws-truth-9" ]
                    |> Query.has [ text "Fresh." ]
        , test "a fact line for another fact leaves the line as it was" <|
            \_ ->
                step (Incoming (E.object [ ( "type", E.string "activity" ), ( "payload", E.object [ ( "kind", E.string "truth" ), ( "id", E.int 7 ), ( "state", E.string "retired" ), ( "pinned", E.bool False ) ] ) ])) model
                    |> html
                    |> Query.find [ id "ws-truth-6" ]
                    |> Query.hasNot [ class "is-struck" ]
        ]



-- THE BELL


bell : Test
bell =
    let
        view event =
            Bell.view
                { config = config
                , open = True
                , unread = 1
                , entries = Bell.Ready { items = [ { kind = "truth", subject = "truth-1", line = "Bo says a fact is wrong", sub = "wrong-40", path = "/workshop/t/305", latestMs = now, unread = True, card = False, note = False, excerpt = "Fact #40", event = event } ], first = 1, more = False, older = False }
                , asked = 0
                , now = now
                }
                |> Query.fromHtml
    in
    describe "the bell's fact entries"
        [ test "drawn as the bell's rows: the line, the fact by its number, the thread; a mark for what happened" <|
            \_ ->
                [ ( Just "disputed", "ws-ico-exclamation-triangle" ), ( Just "flagged", "ws-ico-exclamation-triangle" ), ( Just "resolved", "ws-ico-check" ), ( Just "pin_dropped", "ws-ico-pin" ) ]
                    |> List.map
                        (\( event, icon ) ->
                            view event
                                |> Query.find [ class "ws-bell-item" ]
                                |> Expect.all [ Query.has [ class "is-truth", text "Bo says a fact is wrong", text "Fact #40" ], Query.find [ class "ws-bell-av" ] >> Query.has [ classes [ "ws-ico", icon ] ] ]
                        )
                    |> List.map (\e -> \_ -> e)
                    |> (\checks -> Expect.all checks ())
        ]



-- ROUTES


routes : Test
routes =
    describe "routes"
        [ test "the Knowledge tab and a fact's page round trip under the base" <|
            \_ ->
                [ Route.Knowledge, Route.Truth 17 ]
                    |> List.map (\r -> Route.toPath "/admin/chat" r |> Route.fromPath "/admin/chat")
                    |> Expect.equal [ Just Route.Knowledge, Just (Route.Truth 17) ]
        , test "a fact's address names a positive number, else the host's unknown page" <|
            \_ ->
                [ "/workshop/knowledge/0", "/workshop/knowledge/x", "/workshop/knowledge/1/2" ]
                    |> List.map (Route.fromPath "/workshop")
                    |> Expect.equal [ Nothing, Nothing, Nothing ]
        , test "a fact's page and back keep the list (one pane, its list kept)" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> Page.open (Route.Truth 42)
                    |> Tuple.first
                    |> Page.open Route.Knowledge
                    |> Tuple.first
                    |> html
                    |> Query.has [ id "ws-kn-row-42" ]
        , test "leaving for the Inbox puts the pane away" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> Page.open Route.Inbox
                    |> Tuple.first
                    |> html
                    |> Expect.all [ Query.findAll [ id "ws-knowledge" ] >> Query.count (Expect.equal 0), Query.find [ id "ws-tab-inbox" ] >> Query.has [ attribute (Html.Attributes.attribute "aria-selected" "true") ] ]
        ]



-- EVERY ROW SAYS ITS MESSAGE


msgIds : Test
msgIds =
    test "every message row says its message: a fact line and a dispute line carry data-msg-id" <|
        \_ ->
            let
                d =
                    message 8 (Agent W.deployer) "Bo says a fact used here is wrong (#305)."
            in
            opened "member" bo.id (thread 7 "R") [ saved 6 (truth 42 "A"), { d | kind = "dispute" } ] Nothing
                |> html
                |> Expect.all
                    [ Query.find [ id "ws-truth-6" ] >> Query.has [ attribute (Html.Attributes.attribute "data-msg-id" "6") ]
                    , Query.find [ class "ws-quiet" ] >> Query.has [ attribute (Html.Attributes.attribute "data-msg-id" "8"), text "Bo says a fact used here is wrong (#305)." ]
                    ]



-- THE REVIEW'S FIXES


review : Test
review =
    describe "after review"
        [ test "H1: a correction thread is the server's truth_id, never its title: no starter and wrong-12 is no badge" <|
            \_ ->
                let
                    t =
                        thread 9 "wrong-12"
                in
                Page.init config Route.Inbox
                    |> Tuple.first
                    |> step (GotListing (Ok { role = "owner", me = ann.id, shortcuts = [], threads = [ { t | startedBy = Nothing }, correctionThread ], more = Nothing, people = [], truthsOn = True, skills = 0 }))
                    |> html
                    |> Expect.all
                        [ Query.findAll [ class "is-correction" ] >> Query.count (Expect.equal 1)
                        , Query.find [ class "is-correction" ] >> Query.has [ text "Correction" ]
                        ]
        , test "H1: being corrected links to the correction thread the truth names, else the server's truth_id" <|
            \_ ->
                [ ( truth 40 "L" |> in_ "disputed" |> (\t -> { t | correctionThread = Just 777 }), "/workshop/t/777" )
                , ( truth 40 "L" |> in_ "disputed", "/workshop/t/305" )
                , ( truth 41 "L" |> in_ "disputed", "/workshop/knowledge/41" )
                ]
                    |> List.map
                        (\( t, path ) ->
                            opened "member" bo.id (thread 7 "R") [ saved 5 t ] Nothing
                                |> html
                                |> Query.find [ id "ws-truth-5" ]
                                |> Query.find [ class "ws-truth-state" ]
                                |> Query.has [ attribute (Html.Attributes.href path) ]
                        )
                    |> List.map (\e -> \_ -> e)
                    |> (\checks -> Expect.all checks ())
        , test "H1: the thread read's truth_id is kept when a send answers without it" <|
            \_ ->
                [ W.threadDecoder ]
                    |> List.map (\d -> D.decodeString d "{\"id\":1,\"title\":\"x\",\"last_message_ms\":1,\"last_message_id\":1,\"truth_id\":40}" |> Result.map .truthId)
                    |> Expect.equal [ Ok (Just 40) ]
        , test "H3: Verify these offers Confirm on a fact an owner reviewed, and shows confirmed just now after" <|
            \_ ->
                let
                    verify =
                        knowledgeOf "owner" ann.id
                            |> step (KnowledgeMsg (Knowledge.PickTab Knowledge.Verify))
                            |> step (KnowledgeMsg (Knowledge.GotList 2 (Ok { truths = List.map (withMay "owner" ann.id) rowTruths, tags = [], more = Nothing })))
                in
                Expect.all
                    [ \m -> m |> html |> Query.has [ id "ws-kn-confirm-43" ]
                    , \m ->
                        m
                            |> step (KnowledgeMsg (Knowledge.Act 43 "confirm"))
                            |> step (KnowledgeMsg (Knowledge.Acted 43 (Ok (truth 43 "The gate command runs every suite." |> withMay "owner" ann.id |> (\t -> { t | confirmed = Just { days = 0, byRole = "owner" }, reviewed = True, confirmedAt = Just (now - 30000) })))))
                            |> html
                            |> Query.find [ id "ws-kn-row-43" ]
                            |> Query.has [ text "confirmed just now", id "ws-kn-confirm-43" ]
                    ]
                    verify
        , test "H3: the fact's page offers Confirm on any live fact the server says may be confirmed" <|
            \_ ->
                paged "owner" ann.id (flagged |> (\t -> { t | confirmed = Just { days = 9, byRole = "owner" }, reviewed = True }))
                    |> html
                    |> Query.has [ id "ws-truth-confirm" ]
        , test "M1: a builder's fact says whose and unreviewed: rows, cited lines, the strip, the page's chip" <|
            \_ ->
                let
                    kit =
                        truth 46 "Kit wrote this." |> (\t -> { t | author = { kind = "builder", name = "Kit's agent" }, pinned = True })

                    m =
                        message 4 (Agent W.deployer) "Used it."
                in
                Expect.all
                    [ \_ ->
                        start Route.Knowledge "owner" ann.id True
                            |> step (KnowledgeMsg (Knowledge.GotList 1 (Ok { truths = [ kit ], tags = [], more = Nothing })))
                            |> html
                            |> Query.find [ id "ws-kn-row-46" ]
                            |> Query.has [ text "Kit's agent · read 3 · 4 min old · ", text "unreviewed" ]
                    , \_ ->
                        opened "owner" ann.id (thread 8 "S") [ { m | cites = [ cite kit ] } ] Nothing
                            |> step (ToggleCites 4)
                            |> html
                            |> Query.find [ id "ws-cited-4" ]
                            |> Query.has [ text "Kit's agent", text "unreviewed" ]
                    , \_ ->
                        start Route.Inbox "owner" ann.id True
                            |> step (GotPinned (Ok [ kit ]))
                            |> step NewThread
                            |> step ToggleStrip
                            |> html
                            |> Query.find [ id "ws-strip-list" ]
                            |> Query.has [ text "Kit's agent", text " · unreviewed" ]
                    , \_ ->
                        paged "owner" ann.id kit
                            |> html
                            |> Query.find [ id "ws-truth-card" ]
                            |> Query.has [ text "LIVE", text "UNREVIEWED" ]
                    ]
                    ()
        , test "M2: a change to a listed fact reads it again and patches its row in place; More's pages stay" <|
            \_ ->
                let
                    base =
                        knowledgeOf "owner" ann.id
                            |> step (KnowledgeMsg Knowledge.More)
                            |> step (KnowledgeMsg (Knowledge.GotMore 1 (Ok { truths = [ truth 90 "From page two." ], tags = [], more = Nothing })))

                    lobby =
                        Incoming (E.object [ ( "type", E.string "activity" ), ( "payload", E.object [ ( "kind", E.string "truth" ), ( "id", E.int 42 ), ( "state", E.string "disputed" ), ( "pinned", E.bool True ) ] ) ])

                    patched =
                        base
                            |> step lobby
                            |> step (KnowledgeMsg (Knowledge.GotOne 42 (Ok (truth 42 "Short phones keep the main layout." |> in_ "disputed"))))
                            |> html
                in
                Expect.all
                    [ Query.findAll [ class "ws-kn-row" ] >> Query.count (Expect.equal 5)
                    , Query.find [ id "ws-kn-row-42" ] >> Query.has [ class "is-struck", text "being corrected" ]
                    , Query.has [ id "ws-kn-row-90" ]
                    , Query.findAll [ id "ws-kn-fresh" ] >> Query.count (Expect.equal 0)
                    ]
                    patched
        , test "M2: a fact the list has no row for is counted once, in a state its tab can show, shown only when asked" <|
            \_ ->
                let
                    event id state =
                        Incoming (E.object [ ( "type", E.string "activity" ), ( "payload", E.object [ ( "kind", E.string "truth" ), ( "id", E.int id ), ( "state", E.string state ), ( "pinned", E.bool False ) ] ) ])

                    counted =
                        knowledgeOf "owner" ann.id
                            |> step (event 99 "active")
                            |> step (event 99 "active")
                            |> step (event 98 "active")
                            -- Live shows no ended truth: not counted there.
                            |> step (event 97 "retired")
                in
                Expect.all
                    [ \m -> m |> html |> Query.find [ id "ws-kn-fresh" ] |> Query.has [ text "2 new or changed · Show" ]
                    , \m -> m |> html |> Query.findAll [ class "ws-kn-row" ] |> Query.count (Expect.equal 4)
                    , \m -> m |> step (KnowledgeMsg Knowledge.ShowFresh) |> html |> Query.findAll [ id "ws-kn-fresh" ] |> Query.count (Expect.equal 0)
                    , \m ->
                        m
                            |> step (KnowledgeMsg (Knowledge.PickTab Knowledge.Ended))
                            |> step (KnowledgeMsg (Knowledge.GotList 2 (Ok { truths = [], tags = [], more = Nothing })))
                            |> step (event 97 "retired")
                            |> step (event 96 "active")
                            |> html
                            |> Query.find [ id "ws-kn-fresh" ]
                            |> Query.has [ text "1 new or changed · Show" ]
                    ]
                    counted
        , test "a hundred new facts are counted as 99+, on one line's room" <|
            \_ ->
                let
                    born id =
                        Incoming (E.object [ ( "type", E.string "activity" ), ( "payload", E.object [ ( "kind", E.string "truth" ), ( "id", E.int id ), ( "state", E.string "active" ), ( "pinned", E.bool False ) ] ) ])
                in
                List.foldl (\i m -> step (born (1000 + i)) m) (knowledgeOf "owner" ann.id) (List.range 1 100)
                    |> html
                    |> Query.find [ id "ws-kn-fresh" ]
                    |> Query.has [ text "99+ new or changed · Show" ]
        , test "M3: Escape in the reason's box cancels it; its control has the id the focus returns to" <|
            \_ ->
                let
                    asking =
                        opened "member" bo.id (thread 7 "R") [ saved 6 (truth 42 "A") ] Nothing |> step (Wrong "m6" 42) |> html
                in
                Expect.all
                    [ Query.find [ id "ws-ask-m6-42" ] >> Event.simulate (Event.custom "keydown" (E.object [ ( "key", E.string "Escape" ) ])) >> Event.expect AskCancel
                    , Query.has [ id (T.wrongId "m6" 42) ]
                    ]
                    asking
        , test "M3: the characters left show near the limit, in a room kept for them" <|
            \_ ->
                [ ( String.repeat 1700 "a", "" ), ( String.repeat 1900 "a", "100 left" ) ]
                    |> List.map
                        (\( words, left ) ->
                            opened "member" bo.id (thread 7 "R") [ saved 6 (truth 42 "A") ] Nothing
                                |> step (Wrong "m6" 42)
                                |> step (AskReason words)
                                |> html
                                |> Query.find [ class "ws-ask-left" ]
                                |> Query.has [ text left ]
                        )
                    |> List.map (\e -> \_ -> e)
                    |> (\checks -> Expect.all checks ())
        , test "M4: a malformed fact, cites or correction degrade to absent, never a failed read" <|
            \_ ->
                Expect.all
                    [ \_ ->
                        D.decodeValue W.messageDecoder (messageJson [ ( "truth", E.object [ ( "id", E.string "x" ) ] ), ( "cites", E.list identity [ E.object [ ( "id", E.int 1 ) ], E.object [ ( "id", E.int 2 ), ( "line", E.string "Kept." ), ( "state", E.string "active" ) ] ] ) ])
                            |> Result.map (\m -> ( m.truth == Nothing, List.map .line m.cites ))
                            |> Expect.equal (Ok ( True, [ "Kept." ] ))
                    , \_ ->
                        D.decodeValue W.messageDecoder (messageJson [ ( "cites", E.string "nope" ) ])
                            |> Result.map .cites
                            |> Expect.equal (Ok [])
                    , \_ ->
                        D.decodeValue T.maybeCorrectionDecoder (E.object [ ( "truth", E.int 3 ) ])
                            |> Expect.equal (Ok Nothing)
                    , \_ ->
                        D.decodeValue T.truthDecoder (truthJson [ ( "reads", E.object [ ( "cites", E.int 2 ) ] ), ( "confirmed_by", E.object [ ( "name", E.string "Bo" ) ] ), ( "flags", E.list identity [ E.int 1 ] ), ( "may", E.object [ ( "confirm", E.bool True ) ] ) ])
                            |> Result.map (\t -> ( t.reads, t.confirmedBy, Maybe.map .confirm t.may ))
                            |> Expect.equal (Ok ( 2, Just { name = "Bo", role = "" }, Just True ))
                    , \_ ->
                        D.decodeValue W.messageDecoder (messageJson [ ( "truth", E.object [ ( "id", E.string "x" ) ] ) ])
                            |> Result.map (\m -> Page.rows Time.utc now "u" [ m ] |> List.length)
                            |> Expect.equal (Ok 2)
                    ]
                    ()
        , test "L1: a failed pinned read, unpin and More say the server's sentence" <|
            \_ ->
                Expect.all
                    [ \_ ->
                        start Route.Inbox "owner" ann.id True
                            |> step (GotPinned (Err Api.NetworkError))
                            |> step NewThread
                            |> html
                            |> Query.find [ id "ws-strip-error" ]
                            |> Query.has [ text "Lost the connection. Try again." ]
                    , \_ ->
                        start Route.Inbox "owner" ann.id True
                            |> step (GotPinned (Ok [ truth 70 "A" |> (\t -> { t | pinned = True }) ]))
                            |> step NewThread
                            |> step (Unpin 70)
                            |> step (Unpinned (Err (Api.ApiError { code = "changed", message = "That fact changed meanwhile." })))
                            |> html
                            |> Query.find [ id "ws-strip-error" ]
                            |> Query.has [ text "That fact changed meanwhile." ]
                    , \_ ->
                        knowledgeOf "owner" ann.id
                            |> step (KnowledgeMsg Knowledge.More)
                            |> step (KnowledgeMsg (Knowledge.GotMore 1 (Err Api.NetworkError)))
                            |> html
                            |> Query.find [ id "ws-kn-more-error" ]
                            |> Query.has [ text "Lost the connection. Try again." ]
                    ]
                    ()
        , test "L2: Keep it stays busy until the thread is read again" <|
            \_ ->
                let
                    c =
                        correctionOf Nothing "disputed"

                    kept =
                        inCorrection "owner" ann.id c |> step Keep |> step (Kept (Ok c.truth))
                in
                Expect.all
                    [ \m -> m |> html |> Query.find [ id "ws-keep" ] |> Query.has [ class "is-busy" ]
                    , \m ->
                        m
                            |> step (GotThread (Ok { role = "owner", me = ann.id, thread = correctionThread, shortcuts = [], messages = [], more = False, people = [], reactionKinds = [], correction = Just c }))
                            |> html
                            |> Query.find [ id "ws-keep" ]
                            |> Query.hasNot [ class "is-busy" ]
                    ]
                    kept
        , test "L3: the client draws what the server's may says, no more (a member told they may pin sees Pin)" <|
            \_ ->
                start (Route.Truth 17) "member" bo.id True
                    |> step (KnowledgeMsg (Knowledge.GotStory 17 (Ok (storyOf (flagged |> (\t -> { t | pinned = False, may = Just { confirm = False, dispute = False, dismiss = False, keep = False, withdraw = False, pin = True, unpin = False, retire = False } }))))))
                    |> html
                    |> Expect.all
                        [ Query.has [ id "ws-truth-pin" ]
                        , Query.findAll [ id "ws-truth-confirm" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ id "ws-truth-dismiss" ] >> Query.count (Expect.equal 0)
                        ]
        , test "L5: a line's bidirectional and invisible characters are not drawn" <|
            \_ ->
                T.clean "Use \u{202E}evil\u{202C} \u{200B}words\u{2066}" |> Expect.equal "Use evil words"
        , test "L6: a pinned row says so to a screen reader" <|
            \_ ->
                knowledgeOf "owner" ann.id |> html |> Query.find [ id "ws-kn-row-42" ] |> Query.find [ class "ws-sr-only" ] |> Query.has [ text "Pinned: " ]
        , test "L6: the fourth list says what it lists" <|
            \_ ->
                knowledgeOf "owner" ann.id |> html |> Query.find [ id "ws-kn-tab-flagged" ] |> Query.has [ text "Disputed and flagged" ]
        ]



-- LAYOUT AND THE SWITCH


liveV553 : R.Live
liveV553 =
    { version = Just "v553", sha = Just (String.repeat 20 "a1"), shippedAt = Just now, buildSha = Nothing, matches = False, unrecorded = False }


layout : Test
layout =
    describe "the list head, the switch's first load, what is drawn"
        [ test "the live version rides in the Releases tab in the section bar, with three tabs or two" <|
            \_ ->
                let
                    headOf on =
                        start Route.Inbox "owner" ann.id on
                            |> step (GotReleases (Ok { live = liveV553, releases = [], more = Nothing }))
                            |> html
                in
                Expect.all
                    [ \_ -> headOf True |> Query.find [ id "ws-tab-releases" ] |> Query.find [ id "ws-ver" ] |> Query.has [ text "v553" ]
                    , \_ -> headOf True |> Query.has [ id "ws-tab-knowledge" ]
                    , \_ -> headOf False |> Query.find [ id "ws-tab-releases" ] |> Query.find [ id "ws-ver" ] |> Query.has [ text "v553" ]
                    ]
                    ()
        , test "a first load at the Knowledge address starts nothing until the list says facts are on" <|
            \_ ->
                let
                    first route =
                        Page.init config route |> Tuple.first |> step (Tick (Time.millisToPosix now))

                    landed route on =
                        first route |> step (GotListing (Ok (listing "owner" ann.id on)))
                in
                Expect.all
                    [ \_ -> (first Route.Knowledge).knowledge |> Expect.equal Nothing
                    , \_ -> (first (Route.Truth 42)).knowledge |> Expect.equal Nothing
                    , \_ -> (landed Route.Knowledge False).knowledge |> Expect.equal Nothing
                    , \_ -> landed Route.Knowledge False |> html |> Query.findAll [ id "ws-knowledge" ] |> Query.count (Expect.equal 0)
                    , \_ -> (landed Route.Knowledge True).knowledge |> Maybe.map .truth |> Expect.equal (Just Nothing)
                    , \_ -> (landed (Route.Truth 42) True).knowledge |> Maybe.map .truth |> Expect.equal (Just (Just 42))

                    -- Gone elsewhere before the list answered: nothing starts.
                    , \_ ->
                        first Route.Knowledge
                            |> Page.open Route.Inbox
                            |> Tuple.first
                            |> step (GotListing (Ok (listing "owner" ann.id True)))
                            |> .knowledge
                            |> Expect.equal Nothing
                    ]
                    ()
        , test "the room of N new or changed is there when nothing is new" <|
            \_ ->
                knowledgeOf "owner" ann.id
                    |> html
                    |> Query.find [ class "ws-kn-note" ]
                    |> Query.has [ classes [ "ws-kn-fresh", "is-room" ] ]
        , test "clean leaves out strike overlays, tag characters, blank fillers; separators become spaces" <|
            \_ ->
                T.clean "A̴̶̸B\u{2028}C\u{2029}D\u{E0041}\u{E007F}Eᅟᅠㅤﾠ⠀F\u{202E}G"
                    |> Expect.equal "AB C DEFG"
        , test "a thread's title on a fact's page (where it came from, where it was cited) is drawn clean" <|
            \_ ->
                let
                    bent =
                        { role = "owner", me = ann.id, shortcuts = [], threads = [ thread 7 "Recipe\u{202E} privacyㅤ" ], more = Nothing, people = [ ann, bo ], truthsOn = True, skills = 0 }

                    story =
                        storyOf (withMay "owner" ann.id (truth 42 "A line.")) |> (\st -> { st | citedIn = [ { threadId = 8, title = "Short̶-phone\u{E0041} layout", at = now } ] })
                in
                Page.init config (Route.Truth 42)
                    |> Tuple.first
                    |> step (Tick (Time.millisToPosix now))
                    |> step (GotListing (Ok bent))
                    |> step (KnowledgeMsg (Knowledge.GotStory 42 (Ok story)))
                    |> html
                    |> Expect.all
                        [ Query.has [ text "Recipe privacy" ]
                        , Query.has [ text "Short-phone layout" ]
                        , Query.hasNot [ text "Recipe\u{202E} privacyㅤ" ]
                        ]
        ]



-- THE LAYOUT'S STRUCTURE (0.8.0)


releaseOf : Int -> String -> R.Release
releaseOf n body =
    { id = n, version = "v" ++ String.fromInt n, sha = String.repeat 20 "a1", body = body, threads = [], shippedAt = now - n, live = n == 553 }


withReleases : Page.Model -> Page.Model
withReleases model =
    model |> step (GotReleases (Ok { live = liveV553, releases = [ releaseOf 553 "Point numbers.\nMore words.", releaseOf 552 "Pictures." ], more = Nothing }))


opens : Page.Model -> Expect.Expectation
opens model =
    Page.view model |> Query.fromHtml |> Query.has [ id "workshop", class "is-open" ]


staysOnList : Page.Model -> Expect.Expectation
staysOnList model =
    Page.view model |> Query.fromHtml |> Query.hasNot [ class "is-open" ]


hierarchy : Test
hierarchy =
    describe "the section bar, a list column, the item picked"
        [ test "the section bar holds the sections and the gear; the list column holds no tab" <|
            \_ ->
                start Route.Inbox "owner" ann.id True
                    |> html
                    |> Expect.all
                        [ Query.find [ class "ws-sections" ] >> Query.has [ id "ws-tab-inbox", id "ws-tab-releases", id "ws-tab-knowledge", id "ws-agent-open" ]
                        , Query.find [ class "ws-list" ] >> Query.findAll [ class "ws-tab" ] >> Query.count (Expect.equal 0)
                        ]
        , test "Inbox: the threads and New thread on the left; on the right what to do, with New thread too" <|
            \_ ->
                start Route.Inbox "owner" ann.id True
                    |> html
                    |> Expect.all
                        [ Query.find [ class "ws-list" ] >> Query.has [ id "ws-inbox", id "ws-new", id "ws-archived" ]
                        , Query.find [ class "ws-list" ] >> Query.find [ id "ws-new" ] >> Query.has [ class "ws-btn-primary", text "New thread" ]
                        , Query.find [ class "ws-pane" ] >> Query.has [ id "ws-pane-empty", id "ws-new-empty", text "Pick a thread, or start one." ]
                        ]
        , test "Releases: the versions on the left, the newest in full on the right until another is picked" <|
            \_ ->
                let
                    on =
                        start Route.Releases "owner" ann.id True |> withReleases
                in
                Expect.all
                    [ \m -> m |> html |> Query.find [ class "ws-list" ] |> Query.findAll [ class "ws-rel-row" ] |> Query.count (Expect.equal 2)
                    , \m -> m |> html |> Query.find [ id "ws-rel-row-v553" ] |> Query.has [ attribute (Html.Attributes.attribute "aria-current" "true"), text "Point numbers." ]
                    , \m -> m |> html |> Query.find [ class "ws-pane" ] |> Query.find [ id "ws-rel-detail" ] |> Query.has [ text "Point numbers.\nMore words." ]
                    , \m -> m |> step (PickRelease "v552") |> html |> Query.find [ id "ws-rel-detail" ] |> Query.has [ text "Pictures." ]
                    , \_ -> start (Route.Release "v552") "owner" ann.id True |> withReleases |> html |> Query.find [ id "ws-rel-detail" ] |> Query.has [ text "Pictures." ]
                    , \_ -> start (Route.Release "v552") "owner" ann.id True |> withReleases |> opens
                    , \_ -> start Route.Releases "owner" ann.id True |> withReleases |> (\m -> Page.open (Route.Release "v552") m |> Tuple.first) |> html |> Query.find [ id "ws-rel-detail" ] |> Query.has [ text "Pictures." ]
                    , \m -> m |> step (PickRelease "v552") |> html |> Query.find [ id "ws-rel-row-v552" ] |> Query.has [ attribute (Html.Attributes.attribute "aria-current" "true") ]
                    , \m -> m |> html |> Query.find [ id "ws-rel-row-v552" ] |> Query.has [ attribute (Html.Attributes.href "/workshop/releases?v=v552") ]
                    ]
                    on
        , test "Knowledge: the switch and the facts on the left; on the right the fact its address names, or what facts are" <|
            \_ ->
                Expect.all
                    [ \_ -> knowledgeOf "owner" ann.id |> html |> Query.find [ class "ws-list" ] |> Query.has [ id "ws-knowledge", id "ws-kn-q" ]
                    , \_ -> knowledgeOf "owner" ann.id |> html |> Query.find [ class "ws-pane" ] |> Query.has [ id "ws-kn-pick" ]
                    , \_ ->
                        knowledgeOf "owner" ann.id
                            |> (\m -> Page.open (Route.Truth 42) m |> Tuple.first)
                            |> step (KnowledgeMsg (Knowledge.GotStory 42 (Ok (storyOf (withMay "owner" ann.id (truth 42 "Short phones keep the main layout."))))))
                            |> html
                            |> Expect.all
                                [ Query.find [ class "ws-pane" ] >> Query.has [ id "ws-truth-page" ]
                                , Query.find [ class "ws-list" ] >> Query.find [ id "ws-kn-row-42" ] >> Query.has [ class "is-selected" ]
                                ]
                    ]
                    ()
        , test "On a phone one at a time: the list until an item is picked, then the item (is-open), and back" <|
            \_ ->
                let
                    releases =
                        start Route.Releases "owner" ann.id True |> withReleases
                in
                Expect.all
                    [ \_ -> start Route.Inbox "owner" ann.id True |> staysOnList
                    , \_ -> opened "owner" ann.id (thread 7 "Recipe privacy") [] Nothing |> opens
                    , \_ -> releases |> staysOnList
                    , \_ -> releases |> step (PickRelease "v552") |> opens
                    , \_ -> releases |> step (PickRelease "v552") |> step ReleaseBack |> staysOnList
                    , \_ -> knowledgeOf "owner" ann.id |> staysOnList
                    , \_ -> paged "owner" ann.id (truth 42 "A line.") |> opens
                    , \_ -> start Route.MyAgent "owner" ann.id True |> opens
                    , \_ -> start Route.MyAgent "owner" ann.id True |> html |> Query.findAll [ class "ws-list" ] |> Query.count (Expect.equal 0)
                    ]
                    ()
        , test "My agent: the gear is on, no section is" <|
            \_ ->
                start Route.MyAgent "owner" ann.id True
                    |> html
                    |> Expect.all
                        [ Query.find [ id "ws-agent-open" ] >> Query.has [ class "is-on" ]
                        , Query.findAll [ class "ws-tab is-on" ] >> Query.count (Expect.equal 0)
                        ]
        ]
