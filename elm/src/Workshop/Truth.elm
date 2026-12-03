module Workshop.Truth exposing
    ( Ask
    , AskConfig
    , Cite
    , CitedConfig
    , Confirmed
    , Correction
    , CorrectionConfig
    , Dispute
    , Flag
    , LineConfig
    , Link
    , Listing
    , Story
    , StripConfig
    , Truth
    , Who
    , act
    , ageWords
    , askView
    , authorWords
    , citeDecoder
    , citedView
    , confirmation
    , correctionDecoder
    , correctionView
    , dispute
    , fetch
    , fetchPinned
    , isLive
    , lineView
    , listingDecoder
    , mayConfirm
    , retire
    , storyDecoder
    , storyFetch
    , stripView
    , truthDecoder
    )

{-| The knowledge base as people read it (docs/workshop.md, "Truths", "The
wire: people"): a truth, a cited truth, a correction thread's truth and
dispute, a truth's whole story; the doors that read and act on them; and
the pieces a thread draws of them: a truth born in it (a line with a small
mark), the truths an agent message used (a collapsed row), the "always
read" strip over a new thread, and a correction thread's header.

A truth's words are untrusted: every line, reason and note is drawn with
`Html.text` (a body with `Workshop.Text.view`, the message renderer's own
rules), never as markup, and never as a tag or a thread reference, so a
truth names nobody and notifies nobody.

The server decides who may do what; these pieces only offer it (a refusal
comes back as the server's own sentence).

-}

import Html exposing (Html)
import Html.Attributes as A exposing (class, classList, id)
import Html.Events as E
import Json.Decode as D exposing (Decoder)
import Json.Encode as Enc
import Url
import Workshop.Config exposing (Config)
import Workshop.Http as Api
import Workshop.Icon as Icon



-- TYPES


{-| Who wrote a truth (or a pointer): `deployer` (the main agent),
`builder` (someone's own agent, "Bo's agent") or `seed`.
-}
type alias Who =
    { kind : String
    , name : String
    }


{-| The newest confirmation: an owner's (a review) when there is one, else
a member's; how many days ago.
-}
type alias Confirmed =
    { days : Int
    , byRole : String
    }


{-| An open flag: a builder's "this looks wrong" and its reason (people
read it; agents never do).
-}
type alias Flag =
    { id : Int
    , by : String
    , reason : String
    , at : Int
    }


type alias Truth =
    { id : Int
    , line : String
    , useWhen : String
    , body : Maybe String
    , state : String
    , tags : List String
    , pinned : Bool
    , author : Who
    , confirmed : Maybe Confirmed
    , reviewed : Bool
    , askedBy : Maybe String
    , threadId : Maybe Int
    , createdAt : Int
    , confirmedAt : Maybe Int
    , confirmedBy : Maybe { name : String, role : String }
    , replaces : Maybe Int
    , replacedBy : Maybe Int
    , endedAt : Maybe Int
    , retiredReason : Maybe String
    , flags : List Flag
    , reads : Int
    }


{-| A truth an agent message cited, as the message carries it.
-}
type alias Cite =
    { id : Int
    , line : String
    , state : String
    , author : Who
    , createdAt : Int
    , confirmed : Maybe Confirmed
    , reviewed : Bool
    }


{-| A pointer: the truth at its other end (`line` and `state`, null when
that truth is gone), its note and who made it.
-}
type alias Link =
    { id : Int
    , note : Maybe String
    , by : String
    , line : Maybe String
    , state : Maybe String
    }


{-| A dispute (or a flag: `state` `flagged`, `dismissed`, `promoted`):
who opened it (a person's `id`), why, where it is corrected, how it ended.
-}
type alias Dispute =
    { id : Int
    , state : String
    , outcome : Maybe String
    , threadId : Maybe Int
    , openedKind : String
    , openedId : Maybe String
    , openedName : String
    , reason : Maybe String
    , at : Int
    , resolvedAt : Maybe Int
    }


{-| A correction thread's read: the truth under correction, its dispute,
its pointers.
-}
type alias Correction =
    { truth : Truth
    , dispute : Maybe Dispute
    , linksOut : List Link
    , linksIn : List Link
    }


{-| One truth's whole story (`GET truths/:id`).
-}
type alias Story =
    { truth : Truth
    , history : List Truth
    , historyMore : Bool
    , linksOut : List Link
    , linksIn : List Link
    , citedIn : List { threadId : Int, title : String, at : Int }
    , alongside : List { id : Int, line : String, state : String, count : Int }
    , disputes : List Dispute
    }


{-| A page of the list; `more` is the next page's cursor.
-}
type alias Listing =
    { truths : List Truth
    , tags : List ( String, Int )
    , more : Maybe Int
    }



-- DECODERS


optional : String -> Decoder a -> a -> Decoder a
optional name decoder default =
    D.maybe (D.field name D.value)
        |> D.andThen
            (\present ->
                case present of
                    Just _ ->
                        D.field name decoder

                    Nothing ->
                        D.succeed default
            )


whoDecoder : Decoder Who
whoDecoder =
    D.map2 Who
        (optional "kind" D.string "deployer")
        (optional "name" D.string "Agent")


confirmedDecoder : Decoder Confirmed
confirmedDecoder =
    D.map2 Confirmed (D.field "days" D.int) (D.field "by_role" D.string)


flagDecoder : Decoder Flag
flagDecoder =
    D.map4 Flag
        (D.field "id" D.int)
        (D.at [ "by", "name" ] D.string)
        (D.field "reason" D.string)
        (optional "at_ms" D.int 0)


{-| A truth on people's wire. Its `flags` are the open flags with their
reasons; an agent's shape (`{count, by}`) reads as none.
-}
truthDecoder : Decoder Truth
truthDecoder =
    D.map8
        (\i line useWhen body state tags pinned author ->
            { id = i
            , line = line
            , useWhen = useWhen
            , body = body
            , state = state
            , tags = tags
            , pinned = pinned
            , author = author
            , confirmed = Nothing
            , reviewed = False
            , askedBy = Nothing
            , threadId = Nothing
            , createdAt = 0
            , confirmedAt = Nothing
            , confirmedBy = Nothing
            , replaces = Nothing
            , replacedBy = Nothing
            , endedAt = Nothing
            , retiredReason = Nothing
            , flags = []
            , reads = 0
            }
        )
        (D.field "id" D.int)
        (D.field "line" D.string)
        (optional "use_when" D.string "")
        (optional "body" (D.nullable D.string) Nothing)
        (D.field "state" D.string)
        (optional "tags" (D.list D.string) [])
        (optional "pinned" D.bool False)
        (optional "author" whoDecoder { kind = "deployer", name = "Agent" })
        |> D.andThen
            (\t ->
                D.map8
                    (\confirmed reviewed asked thread created confirmedAt confirmedBy replaces ->
                        { t
                            | confirmed = confirmed
                            , reviewed = reviewed
                            , askedBy = asked
                            , threadId = thread
                            , createdAt = created
                            , confirmedAt = confirmedAt
                            , confirmedBy = confirmedBy
                            , replaces = replaces
                        }
                    )
                    (optional "confirmed" (D.nullable confirmedDecoder) Nothing)
                    (optional "reviewed" D.bool False)
                    (optional "asked_in" (D.nullable (D.at [ "by", "name" ] D.string)) Nothing)
                    (optional "thread_id" (D.nullable D.int) Nothing)
                    (optional "created_at_ms" D.int 0)
                    (optional "confirmed_at_ms" (D.nullable D.int) Nothing)
                    (optional "confirmed_by" (D.nullable (D.map2 (\n r -> { name = n, role = r }) (D.field "name" D.string) (D.field "role" D.string))) Nothing)
                    (optional "replaces" (D.nullable D.int) Nothing)
            )
        |> D.andThen
            (\t ->
                D.map5
                    (\replacedBy ended reason flags reads ->
                        { t | replacedBy = replacedBy, endedAt = ended, retiredReason = reason, flags = flags, reads = reads }
                    )
                    (optional "replaced_by" (D.nullable D.int) Nothing)
                    (optional "ended_at_ms" (D.nullable D.int) Nothing)
                    (optional "retired_reason" (D.nullable D.string) Nothing)
                    (D.oneOf [ D.field "flags" (D.list flagDecoder), D.succeed [] ])
                    (optional "reads" (D.map3 (\c g f -> c + g + f) (D.field "cites" D.int) (D.field "gets" D.int) (D.field "finds" D.int)) 0)
            )


citeDecoder : Decoder Cite
citeDecoder =
    D.map7 Cite
        (D.field "id" D.int)
        (D.field "line" D.string)
        (D.field "state" D.string)
        (optional "author" whoDecoder { kind = "deployer", name = "Agent" })
        (optional "created_at_ms" D.int 0)
        (optional "confirmed" (D.nullable confirmedDecoder) Nothing)
        (optional "reviewed" D.bool False)


linkDecoder : Decoder Link
linkDecoder =
    D.map5 Link
        (D.field "id" D.int)
        (optional "note" (D.nullable D.string) Nothing)
        (optional "by" (D.field "name" D.string) "")
        (optional "line" (D.nullable D.string) Nothing)
        (optional "state" (D.nullable D.string) Nothing)


disputeDecoder : Decoder Dispute
disputeDecoder =
    D.map8
        (\i state outcome thread kind openedId name reason ->
            { id = i, state = state, outcome = outcome, threadId = thread, openedKind = kind, openedId = openedId, openedName = name, reason = reason, at = 0, resolvedAt = Nothing }
        )
        (D.field "id" D.int)
        (D.field "state" D.string)
        (optional "outcome" (D.nullable D.string) Nothing)
        (optional "thread_id" (D.nullable D.int) Nothing)
        (D.at [ "opened_by", "kind" ] D.string)
        (D.oneOf [ D.at [ "opened_by", "id" ] (D.nullable D.string), D.succeed Nothing ])
        (D.oneOf [ D.at [ "opened_by", "name" ] D.string, D.succeed "Someone" ])
        (optional "reason" (D.nullable D.string) Nothing)
        |> D.andThen
            (\d ->
                D.map2 (\at resolved -> { d | at = at, resolvedAt = resolved })
                    (optional "at_ms" D.int 0)
                    (optional "resolved_at_ms" (D.nullable D.int) Nothing)
            )


correctionDecoder : Decoder Correction
correctionDecoder =
    D.map4 Correction
        (D.field "truth" truthDecoder)
        (optional "dispute" (D.nullable disputeDecoder) Nothing)
        (optional "links_out" (D.list linkDecoder) [])
        (optional "links_in" (D.list linkDecoder) [])


storyDecoder : Decoder Story
storyDecoder =
    D.map8 Story
        (D.field "truth" truthDecoder)
        (optional "history" (D.list truthDecoder) [])
        (optional "history_more" D.bool False)
        (optional "links_out" (D.list linkDecoder) [])
        (optional "links_in" (D.list linkDecoder) [])
        (optional "cited_in"
            (D.list
                (D.map3 (\t title at -> { threadId = t, title = title, at = at })
                    (D.field "thread_id" D.int)
                    (D.field "title" D.string)
                    (optional "at_ms" D.int 0)
                )
            )
            []
        )
        (optional "alongside"
            (D.list
                (D.map4 (\i l s c -> { id = i, line = l, state = s, count = c })
                    (D.field "id" D.int)
                    (D.field "line" D.string)
                    (D.field "state" D.string)
                    (D.field "count" D.int)
                )
            )
            []
        )
        (optional "disputes" (D.list disputeDecoder) [])


listingDecoder : Decoder Listing
listingDecoder =
    D.map3 Listing
        (D.field "truths" (D.list truthDecoder))
        (optional "tags" (D.list (D.map2 Tuple.pair (D.field "tag" D.string) (D.field "count" D.int))) [])
        (optional "more" (D.nullable D.int) Nothing)



-- DOORS


{-| A page of the list: `state` (`live`, `unreviewed`, `flagged`,
`ended`, ...), `sort` (`recent`, `read`, `stale`), the words searched
for, a tag, and the cursor after the last page.
-}
fetch : Config -> { state : String, sort : String, q : String, tag : Maybe String, before : Maybe Int } -> (Result Api.Error Listing -> msg) -> Cmd msg
fetch config p toMsg =
    let
        params =
            [ Just ( "state", p.state )
            , Just ( "sort", p.sort )
            , if String.trim p.q == "" then
                Nothing

              else
                Just ( "q", String.trim p.q )
            , Maybe.map (Tuple.pair "tag") p.tag
            , Maybe.map (String.fromInt >> Tuple.pair "before") p.before
            ]
                |> List.filterMap identity
                |> List.map (\( k, v ) -> k ++ "=" ++ Url.percentEncode v)
                |> String.join "&"
    in
    Api.get config (config.apiBase ++ "/truths?" ++ params) listingDecoder toMsg


{-| One truth's whole story, any state.
-}
storyFetch : Config -> Int -> (Result Api.Error Story -> msg) -> Cmd msg
storyFetch config truthId toMsg =
    Api.get config (config.apiBase ++ "/truths/" ++ String.fromInt truthId) storyDecoder toMsg


{-| The "always read" set: the pinned truths (live and disputed).
-}
fetchPinned : Config -> (Result Api.Error (List Truth) -> msg) -> Cmd msg
fetchPinned config toMsg =
    Api.get config (config.apiBase ++ "/truths/pinned") (D.field "truths" (D.list truthDecoder)) toMsg


{-| An act on a truth that answers it as it is now: `confirm`, `dismiss`
(its open flags), `keep` (an owner's keep, or the disputer's withdrawal),
`pin`, `unpin`.
-}
act : Config -> Int -> String -> (Result Api.Error Truth -> msg) -> Cmd msg
act config truthId what toMsg =
    Api.post config
        (config.apiBase ++ "/truths/" ++ String.fromInt truthId ++ "/" ++ what)
        (Enc.object [])
        (D.field "truth" truthDecoder)
        toMsg


{-| "Wrong?": the truth disputed with the reader's reason (none is fine),
answered with the correction thread's id.
-}
dispute : Config -> Int -> String -> (Result Api.Error Int -> msg) -> Cmd msg
dispute config truthId reason toMsg =
    Api.post config
        (config.apiBase ++ "/truths/" ++ String.fromInt truthId ++ "/dispute")
        (if String.trim reason == "" then
            Enc.object []

         else
            Enc.object [ ( "reason", Enc.string (String.trim reason) ) ]
        )
        (D.at [ "thread", "id" ] D.int)
        toMsg


{-| An owner retires a truth, with a reason.
-}
retire : Config -> Int -> String -> (Result Api.Error Truth -> msg) -> Cmd msg
retire config truthId reason toMsg =
    Api.post config
        (config.apiBase ++ "/truths/" ++ String.fromInt truthId ++ "/retire")
        (Enc.object [ ( "reason", Enc.string (String.trim reason) ) ])
        (D.field "truth" truthDecoder)
        toMsg



-- WORDS


isLive : { a | state : String } -> Bool
isLive t =
    t.state == "active"


{-| "The agent" (the main agent), "Bo's agent" (a builder: the server's
name) or "Starter".
-}
authorWords : Who -> String
authorWords who =
    case who.kind of
        "deployer" ->
            "The agent"

        _ ->
            who.name


{-| Where a truth stands with people: `unreviewed` (a builder's no owner
has confirmed), `unconfirmed` (nobody has) or `confirmed` (with how long
ago in `long`).
-}
confirmation : Bool -> { a | author : Who, confirmed : Maybe Confirmed, reviewed : Bool } -> ( String, String )
confirmation long t =
    if t.author.kind == "builder" && not t.reviewed then
        ( "is-unreviewed", "unreviewed" )

    else
        case t.confirmed of
            Nothing ->
                ( "is-unconfirmed", "unconfirmed" )

            Just c ->
                ( "is-confirmed"
                , if long then
                    "confirmed " ++ daysWords c.days

                  else
                    "confirmed"
                )


daysWords : Int -> String
daysWords days =
    if days < 1 then
        "today"

    else
        String.fromInt days ++ " d"


{-| A truth's age: "just now", "4 min", "3 h", "12 d".
-}
ageWords : Int -> Int -> String
ageWords now at =
    let
        minutes =
            (now - at) // 60000
    in
    if now == 0 || at == 0 then
        ""

    else if minutes < 1 then
        "just now"

    else if minutes < 60 then
        String.fromInt minutes ++ " min"

    else if minutes < 24 * 60 then
        String.fromInt (minutes // 60) ++ " h"

    else
        String.fromInt (minutes // (24 * 60)) ++ " d"


{-| Whether the reader may confirm it: a live truth, not confirmed by an
owner yet (an owner) or by anyone yet (a member), and never a member's
own builder's (the server says so too: 403 `own_agent`).
-}
mayConfirm : { role : String, myName : String } -> Truth -> Bool
mayConfirm reader t =
    isLive t
        && (if reader.role == "owner" then
                not t.reviewed

            else
                t.confirmed == Nothing && t.author.name /= reader.myName ++ "'s agent"
           )



-- DISPUTING ("Wrong?")


{-| "Wrong?" asked, inline where it was tapped (`at`: which piece, so a
truth shown twice opens once): the reason being written, the send on its
way, the server's refusal as its own sentence.
-}
type alias Ask =
    { at : String
    , truthId : Int
    , reason : String
    , busy : Bool
    , error : Maybe String
    }


type alias AskConfig msg =
    { onReason : String -> msg
    , onSend : msg
    , onCancel : msg
    }


{-| The reason's box and its two buttons, under the truth. The error's
line is always there (empty), so nothing moves when the server refuses.
-}
askView : AskConfig msg -> Ask -> Html msg
askView cfg ask =
    let
        key =
            ask.at ++ "-" ++ String.fromInt ask.truthId
    in
    Html.form [ class "ws-ask", id ("ws-ask-" ++ key), E.onSubmit cfg.onSend ]
        [ Html.label [ class "ws-ask-label", A.for ("ws-ask-input-" ++ key) ] [ Html.text "What is wrong with it?" ]
        , Html.div [ class "ws-ask-row" ]
            [ Html.input
                [ id ("ws-ask-input-" ++ key)
                , class "ws-ask-input"
                , A.value ask.reason
                , A.maxlength 2000
                , A.placeholder "A short reason (optional)"
                , A.attribute "autocomplete" "off"
                , A.attribute "aria-describedby" ("ws-ask-error-" ++ key)
                , E.onInput cfg.onReason
                ]
                []
            , Html.button
                [ A.type_ "submit"
                , class "ws-agent-btn is-primary ws-ask-send"
                , classList [ ( "is-busy", ask.busy ) ]
                , A.attribute "aria-disabled"
                    (if ask.busy then
                        "true"

                     else
                        "false"
                    )
                ]
                [ Html.text "Dispute" ]
            , Html.button [ A.type_ "button", class "ws-agent-btn", E.onClick cfg.onCancel ] [ Html.text "Cancel" ]
            ]
        , Html.p [ class "ws-ask-error", id ("ws-ask-error-" ++ key), A.attribute "role" "status" ]
            [ Html.text (Maybe.withDefault "" ask.error) ]
        , Html.p [ class "ws-ask-note" ] [ Html.text "The agents stop reading it at once, and a thread opens to correct it." ]
        ]


{-| The "Wrong?" control: it keeps its room whether it is offered or not,
so a line never moves as its truth changes state.
-}
wrongButton : { offered : Bool, label : String, onWrong : msg, open : Bool } -> Html msg
wrongButton w =
    if w.offered then
        Html.button
            [ A.type_ "button"
            , class "ws-wrong"
            , A.attribute "aria-label" ("Wrong? " ++ w.label)
            , A.attribute "aria-expanded"
                (if w.open then
                    "true"

                 else
                    "false"
                )
            , E.onClick w.onWrong
            ]
            [ Html.text "Wrong?" ]

    else
        Html.span [ class "ws-wrong is-room", A.attribute "aria-hidden" "true" ] [ Html.text "Wrong?" ]



-- A TRUTH IN A THREAD


type alias LineConfig msg =
    { href : Int -> String
    , correction : Int -> Maybe String
    , now : Int
    , mayDispute : Bool
    , ask : Maybe Ask
    , onWrong : String -> Int -> msg
    , askConfig : AskConfig msg
    }


{-| What a truth that is no longer live says instead of its confirmation,
and where it leads: being corrected (its correction thread, else its own
page), replaced by another (that one's page), retired.
-}
endedWords : { href : Int -> String, correction : Int -> Maybe String } -> { a | id : Int, state : String } -> Maybe Int -> Maybe (Html msg)
endedWords cfg t replacedBy =
    case t.state of
        "disputed" ->
            Just
                (Html.a
                    [ class "ws-truth-state is-disputed"
                    , A.href (cfg.correction t.id |> Maybe.withDefault (cfg.href t.id))
                    ]
                    [ Html.text "being corrected" ]
                )

        "replaced" ->
            Just
                (case replacedBy of
                    Just next ->
                        Html.a [ class "ws-truth-state is-ended", A.href (cfg.href next) ] [ Html.text ("replaced by #" ++ String.fromInt next) ]

                    Nothing ->
                        Html.span [ class "ws-truth-state is-ended" ] [ Html.text "replaced" ]
                )

        "retired" ->
            Just (Html.span [ class "ws-truth-state is-ended" ] [ Html.text "retired" ])

        "active" ->
            Nothing

        other ->
            Just (Html.span [ class "ws-truth-state is-ended" ] [ Html.text other ])


dot : Html msg
dot =
    Html.span [ class "ws-truth-dot", A.attribute "aria-hidden" "true" ] [ Html.text " · " ]


{-| A truth born in the thread (a `truth` line): a small mark, the line
(a link to its page), one muted line under it (what happened, who wrote
it, its tags, its age, where it stands) and "Wrong?" for a reader who may
dispute it. Once disputed, replaced or retired the line is struck and the
meta line says so.
-}
lineView : LineConfig msg -> { messageId : Int } -> Truth -> Html msg
lineView cfg where_ t =
    let
        at =
            "m" ++ String.fromInt where_.messageId

        asking =
            cfg.ask
                |> Maybe.andThen
                    (\a ->
                        if a.at == at && a.truthId == t.id then
                            Just a

                        else
                            Nothing
                    )

        verb =
            case t.replaces of
                Just old ->
                    "Replaces #" ++ String.fromInt old

                Nothing ->
                    "Saved"

        ( stateClass, stateWords ) =
            confirmation False t

        status =
            case endedWords { href = cfg.href, correction = cfg.correction } t t.replacedBy of
                Just ended ->
                    ended

                Nothing ->
                    Html.span [ class ("ws-truth-state " ++ stateClass) ] [ Html.text stateWords ]

        meta =
            [ Html.span [ class "ws-truth-verb" ] [ Html.text verb ] ]
                ++ List.concatMap (\w -> [ dot, Html.text w ])
                    ([ authorWords t.author ] ++ t.tags ++ List.filter ((/=) "") [ ageWords cfg.now t.createdAt ])
                ++ [ dot, status ]
    in
    Html.div
        [ class "ws-truth"
        , classList [ ( "is-struck", not (isLive t) ) ]
        , id ("ws-truth-" ++ String.fromInt where_.messageId)
        , A.attribute "data-truth" (String.fromInt t.id)
        ]
        [ Html.div [ class "ws-truth-row" ]
            [ Html.span [ class "ws-truth-mark", A.attribute "aria-hidden" "true" ] [ Icon.icon "bookmark-solid" Icon.S16 ]
            , Html.div [ class "ws-truth-main" ]
                [ Html.a [ class "ws-truth-line", A.href (cfg.href t.id) ] [ Html.text t.line ]
                , Html.p [ class "ws-truth-meta" ] meta
                ]
            , wrongButton { offered = cfg.mayDispute && isLive t, label = t.line, onWrong = cfg.onWrong at t.id, open = asking /= Nothing }
            ]
        , case asking of
            Just a ->
                askView cfg.askConfig a

            Nothing ->
                Html.text ""
        ]



-- CITED UNDER AN AGENT MESSAGE


type alias CitedConfig msg =
    { href : Int -> String
    , correction : Int -> Maybe String
    , now : Int
    , mayDispute : Bool
    , ask : Maybe Ask
    , onWrong : String -> Int -> msg
    , askConfig : AskConfig msg
    , open : Bool
    , onToggle : msg
    }


{-| The truths an agent message used: one quiet row, "Used 3 truths" (and
"· 1 being corrected" when one is), a disclosure that opens to a line
each (its age and where it stands, "Wrong?"). The row keeps its height
open or shut; the list opens under it.
-}
citedView : CitedConfig msg -> { messageId : Int } -> List Cite -> Html msg
citedView cfg where_ cites =
    let
        at =
            "c" ++ String.fromInt where_.messageId

        n =
            List.length cites

        corrected =
            List.length (List.filter (\c -> c.state == "disputed") cites)

        listId =
            "ws-cited-" ++ String.fromInt where_.messageId

        item c =
            let
                asking =
                    cfg.ask
                        |> Maybe.andThen
                            (\a ->
                                if a.at == at && a.truthId == c.id then
                                    Just a

                                else
                                    Nothing
                            )

                ( stateClass, stateWords ) =
                    confirmation True c

                status =
                    case endedWords { href = cfg.href, correction = cfg.correction } c Nothing of
                        Just ended ->
                            ended

                        Nothing ->
                            Html.span [ class ("ws-truth-state " ++ stateClass) ] [ Html.text stateWords ]
            in
            Html.li [ class "ws-cited-item", classList [ ( "is-struck", not (isLive c) ) ], A.attribute "data-truth" (String.fromInt c.id) ]
                [ Html.div [ class "ws-truth-row" ]
                    [ Html.div [ class "ws-truth-main" ]
                        [ Html.a [ class "ws-truth-line", A.href (cfg.href c.id) ] [ Html.text c.line ]
                        , Html.p [ class "ws-truth-meta" ]
                            (if ageWords cfg.now c.createdAt == "" then
                                [ status ]

                             else
                                [ Html.text (ageWords cfg.now c.createdAt), dot, status ]
                            )
                        ]
                    , wrongButton { offered = cfg.mayDispute && isLive c, label = c.line, onWrong = cfg.onWrong at c.id, open = asking /= Nothing }
                    ]
                , case asking of
                    Just a ->
                        askView cfg.askConfig a

                    Nothing ->
                        Html.text ""
                ]
    in
    if n == 0 then
        Html.text ""

    else
        Html.div [ class "ws-cited", classList [ ( "is-open", cfg.open ) ] ]
            [ Html.button
                [ A.type_ "button"
                , class "ws-cited-toggle"
                , id ("ws-cited-toggle-" ++ String.fromInt where_.messageId)
                , A.attribute "aria-expanded"
                    (if cfg.open then
                        "true"

                     else
                        "false"
                    )
                , A.attribute "aria-controls" listId
                , E.onClick cfg.onToggle
                ]
                [ Icon.icon "chevron-right" Icon.S12
                , Html.span []
                    [ Html.text
                        ("Used "
                            ++ String.fromInt n
                            ++ (if n == 1 then
                                    " truth"

                                else
                                    " truths"
                               )
                        )
                    ]
                , if corrected > 0 then
                    Html.span [ class "ws-cited-warn" ] [ Html.text (" · " ++ String.fromInt corrected ++ " being corrected") ]

                  else
                    Html.text ""
                ]
            , if cfg.open then
                Html.ul [ class "ws-cited-list", id listId ] (List.map item cites)

              else
                Html.text ""
            ]



-- THE "ALWAYS READ" STRIP


type alias StripConfig msg =
    { href : Int -> String
    , open : Bool
    , onToggle : msg
    , owner : Bool
    , onUnpin : Int -> msg
    , busy : Maybe Int
    }


{-| Over a new thread: "The agent reads 12 truths first", a disclosure
opening to the pinned lines (an owner may unpin each). Nothing while none
is pinned.
-}
stripView : StripConfig msg -> List Truth -> Html msg
stripView cfg pinned =
    let
        n =
            List.length pinned
    in
    if n == 0 then
        Html.text ""

    else
        Html.section [ class "ws-strip", id "ws-strip", classList [ ( "is-open", cfg.open ) ], A.attribute "aria-label" "Always read" ]
            [ Html.button
                [ A.type_ "button"
                , class "ws-strip-toggle"
                , id "ws-strip-toggle"
                , A.attribute "aria-expanded"
                    (if cfg.open then
                        "true"

                     else
                        "false"
                    )
                , A.attribute "aria-controls" "ws-strip-list"
                , E.onClick cfg.onToggle
                ]
                [ Icon.icon "pin" Icon.S16
                , Html.span [ class "ws-strip-words" ]
                    [ Html.text
                        ("The agent reads "
                            ++ String.fromInt n
                            ++ (if n == 1 then
                                    " truth first"

                                else
                                    " truths first"
                               )
                        )
                    ]
                , Icon.icon "chevron-down" Icon.S16
                ]
            , if cfg.open then
                Html.ul [ class "ws-strip-list", id "ws-strip-list" ]
                    (List.map
                        (\t ->
                            Html.li [ class "ws-strip-item", classList [ ( "is-struck", not (isLive t) ) ] ]
                                [ Html.a [ class "ws-strip-line", A.href (cfg.href t.id) ] [ Html.text t.line ]
                                , if cfg.owner then
                                    Html.button
                                        [ A.type_ "button"
                                        , class "ws-strip-unpin"
                                        , id ("ws-unpin-" ++ String.fromInt t.id)
                                        , A.attribute "aria-label" ("Unpin " ++ t.line)
                                        , A.attribute "data-tip" "Unpin"
                                        , A.disabled (cfg.busy == Just t.id)
                                        , E.onClick (cfg.onUnpin t.id)
                                        ]
                                        [ Icon.icon "pin-slash" Icon.S16 ]

                                  else
                                    Html.text ""
                                ]
                        )
                        pinned
                    )

              else
                Html.text ""
            ]



-- A CORRECTION THREAD'S HEADER


type alias CorrectionConfig msg =
    { href : Int -> String
    , threadHref : Int -> String
    , threadTitle : Int -> Maybe String
    , now : Int
    , me : String
    , role : String
    , busy : Bool
    , error : Maybe String
    , onKeep : msg
    }


{-| What a correction thread is about, at its top: the truth (struck,
"Withheld from agents" while it is disputed), who disputed it and when,
where it came from, its pointers, and how it ends: Keep it (an owner), or
Withdraw (the person who disputed it). Resolved, the stamp says how.
-}
correctionView : CorrectionConfig msg -> Correction -> Html msg
correctionView cfg c =
    let
        t =
            c.truth

        open =
            t.state == "disputed"

        disputer =
            c.dispute |> Maybe.andThen .openedId

        mine =
            disputer /= Nothing && disputer == Just cfg.me

        keepLabel =
            if mine then
                Just "Withdraw"

            else if cfg.role == "owner" then
                Just "Keep it"

            else
                Nothing

        from =
            case t.threadId of
                Just tid ->
                    [ Html.text "From "
                    , Html.a [ class "ws-link", A.href (cfg.threadHref tid) ]
                        [ Html.text (cfg.threadTitle tid |> Maybe.withDefault ("thread " ++ String.fromInt tid)) ]
                    , dot
                    ]

                Nothing ->
                    []

        provenance =
            from
                ++ [ Html.text (authorWords t.author) ]
                ++ (case t.askedBy of
                        Just name ->
                            [ dot, Html.text ("asked in a message by " ++ name) ]

                        Nothing ->
                            []
                   )
                ++ (if ageWords cfg.now t.createdAt == "" then
                        []

                    else
                        [ dot, Html.text (ageWords cfg.now t.createdAt) ]
                   )

        stamp =
            case ( t.state, c.dispute |> Maybe.andThen .outcome ) of
                ( "active", Just "withdrawn" ) ->
                    Just ( "is-held", "minus-circle", "Withdrawn: the truth stands" )

                ( "active", _ ) ->
                    Just ( "", "check-circle", "Kept: the truth stands" )

                ( "replaced", _ ) ->
                    Just
                        ( ""
                        , "check-circle"
                        , "Corrected"
                            ++ (case t.replacedBy of
                                    Just n ->
                                        ": replaced by #" ++ String.fromInt n

                                    Nothing ->
                                        ""
                               )
                        )

                ( "retired", _ ) ->
                    Just ( "", "check-circle", "Corrected: retired" )

                _ ->
                    Nothing

        pointers =
            List.map (\l -> ( "Points to", l )) c.linksOut ++ List.map (\l -> ( "Pointed from", l )) c.linksIn
    in
    Html.article [ class "ws-card ws-correction", classList [ ( "is-open", open ), ( "is-struck", not (isLive t) ) ], id "ws-correction" ]
        [ Html.div [ class "ws-card-top" ]
            [ Html.span [ class "ws-card-eyebrow" ]
                [ Icon.icon "exclamation-triangle" Icon.S16
                , Html.text
                    (if open then
                        "CORRECTING"

                     else
                        "CORRECTION"
                    )
                ]
            , Html.span [ class "ws-time" ] [ Html.text ("#" ++ String.fromInt t.id) ]
            ]
        , Html.h3 [ class "ws-correction-line" ] [ Html.a [ A.href (cfg.href t.id) ] [ Html.text t.line ] ]
        , if open then
            Html.p [ class "ws-withheld" ] [ Icon.icon "lock-closed" Icon.S12, Html.text "Withheld from agents" ]

          else
            Html.text ""
        , case c.dispute of
            Just d ->
                Html.p [ class "ws-correction-meta" ]
                    [ Html.text "Disputed by "
                    , Html.strong [] [ Html.text d.openedName ]
                    , Html.text
                        (if ageWords cfg.now d.at == "" then
                            ""

                         else
                            " · " ++ ageWords cfg.now d.at
                        )
                    ]

            Nothing ->
                Html.text ""
        , Html.p [ class "ws-correction-meta" ] provenance
        , if pointers == [] then
            Html.text ""

          else
            Html.dl [ class "ws-correction-links" ]
                (List.concatMap
                    (\( label, l ) ->
                        [ Html.dt [] [ Html.text label ]
                        , Html.dd [] [ Html.a [ A.href (cfg.href l.id) ] [ Html.text (Maybe.withDefault ("#" ++ String.fromInt l.id) l.line) ] ]
                        ]
                    )
                    pointers
                )
        , Html.div [ class "ws-card-foot ws-correction-foot" ]
            (case stamp of
                Just ( tone, icon, words ) ->
                    [ Html.p [ class ("ws-stamp " ++ tone), id "ws-correction-stamp" ]
                        [ Icon.icon icon Icon.S20, Html.span [ class "ws-stamp-words" ] [ Html.text words ] ]
                    ]

                Nothing ->
                    [ case keepLabel of
                        Just label ->
                            Html.button
                                [ A.type_ "button"
                                , class "ws-hold"
                                , id "ws-keep"
                                , classList [ ( "is-busy", cfg.busy ) ]
                                , A.disabled cfg.busy
                                , E.onClick cfg.onKeep
                                ]
                                [ Html.text label ]

                        Nothing ->
                            Html.p [ class "ws-card-wait" ] [ Html.text "Say why below; the agent proposes the fix." ]
                    , Html.p [ class "ws-correction-error", A.attribute "role" "status" ] [ Html.text (Maybe.withDefault "" cfg.error) ]
                    ]
            )
        ]
