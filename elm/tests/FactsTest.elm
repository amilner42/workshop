module FactsTest exposing (suite)

{-| A list row's facts (docs/client.md, "The list's rows"): who has
written (discs in each person's own colour, four at most then "+N"), how
many messages, how many releases (its room kept at none), live as the
lobby's lines land.
-}

import Expect
import Html.Attributes
import Json.Encode as E
import Test exposing (Test, describe, test)
import Test.Html.Query as Query
import Test.Html.Selector exposing (attribute, class, id, text)
import Workshop.Api as W
import Workshop.Config as Config
import Workshop.Page as Page exposing (Msg(..))
import Workshop.Route as Route


person : String -> String -> W.Named
person i n =
    { id = i, name = n }


ann : W.Named
ann =
    person "a1b2" "ann"


bo : W.Named
bo =
    person "c3d4" "bo"


thread : Int -> List W.Named -> Int -> Int -> W.Thread
thread n people messages releases =
    { id = n, title = "T" ++ String.fromInt n, lastMessageMs = 1000 * n, lastMessageId = n, unread = 0, status = Nothing, needsYou = False, preview = Nothing, archived = False, agent = Nothing, startedBy = Nothing, starterAgent = Nothing, messages = messages, releases = releases, participants = people, pinned = False, truthId = Nothing }


listed : List W.Thread -> Page.Model
listed threads =
    let
        ( model, _ ) =
            Page.init Config.defaults Route.Inbox
    in
    step (GotListing (Ok { role = "owner", me = "a1b2", shortcuts = [], threads = threads, more = Nothing, people = [ ann, bo ], truthsOn = False, skills = 0 })) model


step : Msg -> Page.Model -> Page.Model
step msg model =
    let
        ( next, _, _ ) =
            Page.update msg model
    in
    next


row : Int -> Page.Model -> Query.Single Msg
row n model =
    Page.view model
        |> Query.fromHtml
        |> Query.find [ attribute (Html.Attributes.href ("/workshop/t/" ++ String.fromInt n)) ]


line : Int -> String -> String -> Bool -> Msg
line threadId kind author agent =
    Incoming
        (E.object
            [ ( "type", E.string "activity" )
            , ( "payload"
              , E.object
                    [ ( "thread_id", E.int threadId )
                    , ( "kind", E.string kind )
                    , ( "message_id", E.int 99 )
                    , ( "at_ms", E.int 99000 )
                    , ( "author_id"
                      , if agent then
                            E.null

                        else
                            E.string author
                      )
                    , ( "preview"
                      , E.object
                            [ ( "agent", E.bool agent )
                            , ( "author_id"
                              , if agent then
                                    E.null

                                else
                                    E.string author
                              )
                            , ( "name"
                              , E.string
                                    (if author == "e5f6" then
                                        "cy"

                                     else
                                        author
                                    )
                              )
                            , ( "text", E.string "hi" )
                            , ( "images", E.int 0 )
                            , ( "card", E.null )
                            ]
                      )
                    ]
              )
            ]
        )


suite : Test
suite =
    describe "A list row's facts"
        [ test "who wrote: their initials, in order, each in a colour of their own; the names in the tip" <|
            \_ ->
                row 1 (listed [ thread 1 [ ann, bo ] 5 0 ])
                    |> Query.find [ class "ws-facts-people" ]
                    |> Expect.all
                        [ Query.findAll [ class "ws-av" ] >> Query.count (Expect.equal 2)
                        , Query.findAll [ class "ws-av" ] >> Query.first >> Query.has [ text "A" ]
                        , Query.findAll [ class "ws-av" ] >> Query.index 1 >> Query.has [ text "B" ]
                        , Query.has [ attribute (Html.Attributes.attribute "data-tip" "ann, bo") ]
                        , \q ->
                            List.range 0 5
                                |> List.map (\k -> q |> Query.findAll [ class ("is-hue-" ++ String.fromInt k) ] |> Query.count (Expect.atMost 1))
                                |> List.map (\e -> \_ -> e)
                                |> (\es -> Expect.all es ())
                        ]
        , test "four discs at most, then +N" <|
            \_ ->
                row 1 (listed [ thread 1 (List.map (\i -> person ("p" ++ String.fromInt i) ("p" ++ String.fromInt i)) (List.range 1 6)) 9 0 ])
                    |> Query.find [ class "ws-facts-people" ]
                    |> Expect.all
                        [ Query.findAll [ class "ws-av" ] >> Query.count (Expect.equal 4)
                        , Query.find [ class "ws-facts-more" ] >> Query.has [ text "+2" ]
                        ]
        , test "nobody yet: no discs; the counts still there" <|
            \_ ->
                row 1 (listed [ thread 1 [] 1 0 ])
                    |> Expect.all
                        [ Query.findAll [ class "ws-facts-people" ] >> Query.count (Expect.equal 0)
                        , Query.findAll [ class "ws-fact" ] >> Query.first >> Query.has [ text "1", attribute (Html.Attributes.attribute "aria-label" "1 message") ]
                        ]
        , test "the releases: kept room while none, the count once there are" <|
            \_ ->
                Expect.all
                    [ \_ -> row 1 (listed [ thread 1 [] 3 0 ]) |> Query.findAll [ class "ws-fact" ] |> Query.index 1 |> Query.has [ class "is-none" ]
                    , \_ -> row 1 (listed [ thread 1 [] 3 2 ]) |> Query.findAll [ class "ws-fact" ] |> Query.index 1 |> Query.has [ text "2", attribute (Html.Attributes.attribute "aria-label" "2 releases") ]
                    , \_ -> row 1 (listed [ thread 1 [] 3 2 ]) |> Query.findAll [ class "ws-fact" ] |> Query.index 1 |> Query.hasNot [ class "is-none" ]
                    ]
                    ()
        , test "live: a person's first text adds them and counts; their next only counts; the agent's only counts" <|
            \_ ->
                let
                    base =
                        listed [ thread 1 [ ann ] 2 0, thread 2 [] 0 0 ]

                    facts m =
                        Page.view m |> Query.fromHtml |> Query.find [ attribute (Html.Attributes.href "/workshop/t/1") ]

                    cy =
                        base |> step (line 1 "text" "e5f6" False)
                in
                Expect.all
                    [ \_ -> facts cy |> Query.find [ class "ws-facts-people" ] |> Query.findAll [ class "ws-av" ] |> Query.count (Expect.equal 2)
                    , \_ -> facts cy |> Query.findAll [ class "ws-fact-n" ] |> Query.first |> Query.has [ text "3" ]
                    , \_ -> facts (cy |> step (line 1 "text" "e5f6" False)) |> Query.find [ class "ws-facts-people" ] |> Query.findAll [ class "ws-av" ] |> Query.count (Expect.equal 2)
                    , \_ -> facts (cy |> step (line 1 "text" "e5f6" False)) |> Query.findAll [ class "ws-fact-n" ] |> Query.first |> Query.has [ text "4" ]
                    , \_ -> facts (base |> step (line 1 "text" "" True)) |> Query.find [ class "ws-facts-people" ] |> Query.findAll [ class "ws-av" ] |> Query.count (Expect.equal 1)
                    , \_ -> facts (base |> step (line 1 "text" "" True)) |> Query.findAll [ class "ws-fact-n" ] |> Query.first |> Query.has [ text "3" ]
                    , \_ -> facts (base |> step (line 1 "status" "" True)) |> Query.findAll [ class "ws-fact-n" ] |> Query.first |> Query.has [ text "2" ]
                    ]
                    ()
        , test "a person's colour is the same in the list and the @ picker" <|
            \_ ->
                let
                    open =
                        Tuple.first (Page.init Config.defaults (Route.Thread 1))
                            |> step (GotListing (Ok { role = "owner", me = "a1b2", shortcuts = [], threads = [ thread 1 [ bo ] 1 0 ], more = Nothing, people = [ ann, bo ], truthsOn = False, skills = 0 }))
                            |> step (GotThread (Ok { role = "owner", me = "a1b2", thread = thread 1 [ bo ] 1 0, shortcuts = [], messages = [], more = False, people = [ ann, bo ], reactionKinds = [], correction = Nothing }))
                            |> step (DraftChanged "@b")

                    hueOf q =
                        List.range 0 5
                            |> List.filter (\k -> (q |> Query.findAll [ class ("is-hue-" ++ String.fromInt k) ] |> Query.count (Expect.equal 1)) == Expect.pass)
                in
                Expect.equal
                    (hueOf (Page.view open |> Query.fromHtml |> Query.find [ id "ws-mentions" ]))
                    (hueOf (Page.view open |> Query.fromHtml |> Query.find [ class "ws-facts-people" ]))
        , test "work in hand: Working and Queued in the row, the words in the tip; the preview stays" <|
            \_ ->
                let
                    with st t =
                        { t | status = Just { state = st, text = "the sheet", expiresAt = 9007199254740991, agent = Nothing }, preview = Just { agent = True, authorId = Nothing, name = "Agent", text = "hello", images = 0, card = Nothing } }
                in
                Expect.all
                    [ \_ -> row 1 (listed [ with "building" (thread 1 [] 1 0) ]) |> Query.find [ class "ws-work" ] |> Query.has [ class "is-building", text "Working", attribute (Html.Attributes.attribute "data-tip" "Working · the sheet") ]
                    , \_ -> row 1 (listed [ with "queued" (thread 1 [] 1 0) ]) |> Query.find [ class "ws-work" ] |> Query.has [ class "is-queued", text "Queued" ]
                    , \_ -> row 1 (listed [ with "queued" (thread 1 [] 1 0) ]) |> Query.has [ text "Agent: hello" ]
                    , \_ -> row 1 (listed [ thread 1 [] 1 0 ]) |> Query.findAll [ class "ws-work" ] |> Query.count (Expect.equal 0)
                    , \_ -> row 1 (listed [ with "deploying" (thread 1 [] 1 0) ]) |> Query.findAll [ class "ws-work" ] |> Query.count (Expect.equal 0)
                    ]
                    ()
        , test "live: the lobby's status line sets and clears a row's work, the thread not open" <|
            \_ ->
                let
                    said st =
                        Incoming
                            (E.object
                                [ ( "type", E.string "activity" )
                                , ( "payload"
                                  , E.object
                                        [ ( "thread_id", E.int 2 )
                                        , ( "kind", E.string "status" )
                                        , ( "status"
                                          , case st of
                                                Just state ->
                                                    E.object [ ( "state", E.string state ), ( "text", E.string "behind x" ), ( "expires_at_ms", E.null ) ]

                                                Nothing ->
                                                    E.null
                                          )
                                        ]
                                  )
                                ]
                            )

                    queued =
                        listed [ thread 1 [] 0 0, thread 2 [] 0 0 ] |> step (said (Just "queued"))
                in
                Expect.all
                    [ \_ -> row 2 queued |> Query.find [ class "ws-work" ] |> Query.has [ text "Queued", attribute (Html.Attributes.attribute "data-tip" "Queued · behind x") ]
                    , \_ -> row 2 (queued |> step (said Nothing)) |> Query.findAll [ class "ws-work" ] |> Query.count (Expect.equal 0)
                    , \_ -> row 1 queued |> Query.findAll [ class "ws-work" ] |> Query.count (Expect.equal 0)
                    ]
                    ()
        ]
