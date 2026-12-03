module Workshop.Releases exposing
    ( Live
    , Page
    , Release
    , ReleaseThread
    , ViewConfig
    , exact
    , fetch
    , liveLine
    , note
    , pageDecoder
    , relative
    , view
    )

{-| The Workshop's releases (`GET <apiBase>/releases`, the page's
`<pageBase>/releases`): one entry per deploy, written by the agent, newest
first, and what is live as the answering machine sees it.

The pane: the live version under the title, a quiet note when the running
build has no entry, then one entry per deploy: its version, when
(relative; the exact time in the tip), the short commit, the agent's words
(drawn as text, `Workshop.Text`) and the threads that asked. (The newest
version rides in the Releases tab while there is no Knowledge tab, `Workshop.Page`.)

A release is information about a deploy, never an approval.

-}

import Html exposing (Html)
import Html.Attributes as A exposing (class, classList, id)
import Html.Events as E
import Html.Keyed as Keyed
import Json.Decode as D exposing (Decoder)
import Time
import Workshop.Config exposing (Config)
import Workshop.Http as Api
import Workshop.Icon as Icon
import Workshop.Text as Text
import Workshop.Time exposing (clock, month, monthNumber, weekday)


{-| The newest entry's version, commit and time; the commit the answering
machine runs (`Nothing`: it does not know); whether they are one commit;
and whether the running build is one no entry speaks for.
-}
type alias Live =
    { version : Maybe String
    , sha : Maybe String
    , shippedAt : Maybe Int
    , buildSha : Maybe String
    , matches : Bool
    , unrecorded : Bool
    }


type alias ReleaseThread =
    { id : Int
    , title : String
    }


type alias Release =
    { id : Int
    , version : String
    , sha : String
    , body : String
    , threads : List ReleaseThread
    , shippedAt : Int
    , live : Bool
    }


{-| A page; `more` is the next page's cursor (the last entry's number).
-}
type alias Page =
    { live : Live
    , releases : List Release
    , more : Maybe Int
    }


liveDecoder : Decoder Live
liveDecoder =
    D.map6 Live
        (D.field "version" (D.nullable D.string))
        (D.field "sha" (D.nullable D.string))
        (D.field "shipped_at_ms" (D.nullable D.int))
        (D.field "build_sha" (D.nullable D.string))
        (D.oneOf [ D.field "matches" D.bool, D.succeed False ])
        (D.oneOf [ D.field "unrecorded" D.bool, D.succeed False ])


releaseDecoder : Decoder Release
releaseDecoder =
    D.map7 Release
        (D.field "id" D.int)
        (D.field "version" D.string)
        (D.field "sha" D.string)
        (D.field "body" D.string)
        (D.oneOf
            [ D.field "threads" (D.list (D.map2 ReleaseThread (D.field "id" D.int) (D.field "title" D.string)))
            , D.succeed []
            ]
        )
        (D.field "shipped_at_ms" D.int)
        (D.oneOf [ D.field "live" D.bool, D.succeed False ])


pageDecoder : Decoder Page
pageDecoder =
    D.map3 Page
        (D.field "live" liveDecoder)
        (D.field "releases" (D.list releaseDecoder))
        (D.oneOf [ D.field "more" (D.nullable D.int), D.succeed Nothing ])


{-| The newest page, or the page of entries numbered below `before`.
-}
fetch : Config -> Maybe Int -> (Result Api.Error Page -> msg) -> Cmd msg
fetch config before toMsg =
    Api.get config
        (config.apiBase
            ++ "/releases"
            ++ (case before of
                    Just n ->
                        "?before=" ++ String.fromInt n

                    Nothing ->
                        ""
               )
        )
        pageDecoder
        toMsg


{-| What the pane draws: the newest page and the older entries after it,
the next cursor, and where a thread chip leads (`threadHref`).
-}
type alias ViewConfig msg =
    { page : Maybe Page
    , older : List Release
    , more : Maybe Int
    , loadingOlder : Bool
    , failed : Bool
    , now : Int
    , zone : Time.Zone
    , threadHref : Int -> String
    , onOlder : msg
    , onRetry : msg
    }


short : String -> String
short sha =
    String.left 7 sha


{-| "Live: v553 · a1b2c3d · shipped 12:40 pm", or what is known of it.
-}
liveLine : Time.Zone -> Int -> Live -> String
liveLine zone now live =
    case ( live.version, live.sha ) of
        ( Just version, Just sha ) ->
            "Live: "
                ++ version
                ++ " · "
                ++ short sha
                ++ (case live.shippedAt of
                        Just at ->
                            " · shipped " ++ when zone now at

                        Nothing ->
                            ""
                   )

        _ ->
            case live.buildSha of
                Just build ->
                    "Running " ++ short build

                Nothing ->
                    "Nothing written up yet"


{-| The quiet note: the running build is one no entry speaks for (a deploy
not written up yet, or a rollback). Per machine: mid-roll, two may differ.
-}
note : Live -> Maybe String
note live =
    case ( live.unrecorded, live.buildSha ) of
        ( True, Just build ) ->
            Just ("Running build " ++ short build ++ " has no entry yet.")

        _ ->
            Nothing


view : ViewConfig msg -> List (Html msg)
view config =
    let
        live =
            Maybe.map .live config.page

        entries =
            (config.page |> Maybe.map .releases |> Maybe.withDefault []) ++ config.older
    in
    -- No back arrow: the Inbox tab, over this pane on every width, is the
    -- way back.
    [ Html.header [ class "ws-head ws-rel-head" ]
        [ Html.div [ class "ws-head-main" ]
            [ Html.h2 [ class "ws-head-title ws-rel-title" ] [ Html.text "Releases" ]
            , Html.div [ class "ws-head-status" ]
                [ Html.span [ class "ws-head-quiet ws-rel-live", id "ws-rel-live" ]
                    [ Html.text (live |> Maybe.map (liveLine config.zone config.now) |> Maybe.withDefault "") ]
                ]
            ]
        , Html.span [ class "ws-icon-btn is-blank" ] []
        ]
    , Html.div [ class "ws-log ws-rel-log", id "ws-releases" ]
        [ Html.div [ class "ws-rel-list" ]
            ((case live |> Maybe.andThen note of
                Just words ->
                    [ Html.p [ class "ws-rel-note", id "ws-rel-note" ] [ Html.text words ] ]

                Nothing ->
                    []
             )
                ++ (case ( config.page, entries ) of
                        ( Nothing, _ ) ->
                            if config.failed then
                                -- A 404 included: mid-roll, an older machine
                                -- has no releases yet. Never the unknown page.
                                [ Html.div [ class "ws-empty ws-list-empty", id "ws-rel-failed" ]
                                    [ Html.p [] [ Html.text "Couldn't load the releases." ]
                                    , Html.button [ A.type_ "button", class "ws-older", id "ws-rel-retry", E.onClick config.onRetry ]
                                        [ Html.text "Retry" ]
                                    ]
                                ]

                            else
                                List.repeat 3 (Html.div [ class "ws-skel ws-rel-skel" ] [])

                        ( Just _, [] ) ->
                            [ Html.p [ class "ws-empty ws-rel-empty", id "ws-rel-empty" ] [ Html.text "No releases written up yet." ] ]

                        ( Just _, _ ) ->
                            [ Keyed.node "ol"
                                [ class "ws-rel-entries" ]
                                (List.map (\r -> ( String.fromInt r.id, entry config r )) entries)
                            ]
                   )
                ++ (case config.more of
                        Just _ ->
                            [ Html.button
                                [ A.type_ "button"
                                , class "ws-older"
                                , id "ws-rel-older"
                                , classList [ ( "is-busy", config.loadingOlder ) ]
                                , E.onClick config.onOlder
                                ]
                                [ Html.text "Older" ]
                            ]

                        Nothing ->
                            []
                   )
            )
        ]
    ]


entry : ViewConfig msg -> Release -> Html msg
entry config release =
    Html.li [ class "ws-rel-entry", classList [ ( "is-live", release.live ) ], A.attribute "data-version" release.version ]
        [ Html.div [ class "ws-rel-top" ]
            [ Html.strong [ class "ws-rel-version" ] [ Html.text release.version ]
            , if release.live then
                Html.span [ class "ws-rel-live-chip" ] [ Html.text "LIVE" ]

              else
                Html.text ""
            , Html.span
                [ class "ws-rel-time", A.attribute "data-tip" (exact config.zone release.shippedAt) ]
                [ Html.text (relative config.zone config.now release.shippedAt) ]
            , Html.code [ class "ws-rel-sha", A.attribute "data-tip" release.sha ] [ Html.text (short release.sha) ]
            ]
        , Html.p [ class "ws-rel-body" ] (Text.view release.body)
        , if List.isEmpty release.threads then
            Html.text ""

          else
            Html.div [ class "ws-rel-threads" ]
                (List.map
                    (\t ->
                        Html.a [ A.href (config.threadHref t.id), class "ws-rel-thread" ]
                            [ Icon.icon "chat-bubble-left-right" Icon.S16
                            , Html.span [ class "ws-rel-thread-title" ] [ Html.text t.title ]
                            ]
                    )
                    release.threads
                )
        ]



-- TIME WORDS


{-| "just now", "5 min ago", "3 h ago", "yesterday", "4 days ago", else
"29 Nov" (and the year when it is not this one).
-}
relative : Time.Zone -> Int -> Int -> String
relative zone now at =
    let
        minutes =
            (now - at) // 60000
    in
    if now == 0 then
        day zone now at

    else if minutes < 1 then
        "just now"

    else if minutes < 60 then
        String.fromInt minutes ++ " min ago"

    else if dayOf zone at == dayOf zone now then
        String.fromInt (minutes // 60) ++ " h ago"

    else if dayOf zone at == dayOf zone (now - 86400000) then
        "yesterday"

    else if minutes < 7 * 24 * 60 then
        String.fromInt (max 2 (minutes // (24 * 60))) ++ " days ago"

    else
        day zone now at


{-| "Sun 29 Nov 2026, 12:40 pm".
-}
exact : Time.Zone -> Int -> String
exact zone at =
    let
        p =
            Time.millisToPosix at
    in
    weekday (Time.toWeekday zone p)
        ++ " "
        ++ String.fromInt (Time.toDay zone p)
        ++ " "
        ++ month (Time.toMonth zone p)
        ++ " "
        ++ String.fromInt (Time.toYear zone p)
        ++ ", "
        ++ clock zone at


when : Time.Zone -> Int -> Int -> String
when zone now at =
    if dayOf zone at == dayOf zone now then
        clock zone at

    else
        day zone now at ++ ", " ++ clock zone at


day : Time.Zone -> Int -> Int -> String
day zone now at =
    let
        p =
            Time.millisToPosix at

        year =
            Time.toYear zone p
    in
    String.fromInt (Time.toDay zone p)
        ++ " "
        ++ month (Time.toMonth zone p)
        ++ (if year == Time.toYear zone (Time.millisToPosix now) then
                ""

            else
                " " ++ String.fromInt year
           )


dayOf : Time.Zone -> Int -> ( Int, Int, Int )
dayOf zone ms =
    let
        p =
            Time.millisToPosix ms
    in
    ( Time.toYear zone p, monthNumber (Time.toMonth zone p), Time.toDay zone p )
