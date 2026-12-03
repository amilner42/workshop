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
    , May
    , Story
    , StripConfig
    , Truth
    , Who
    , act
    , ageWords
    , askView
    , authorWords
    , byBuilder
    , citeDecoder
    , citedView
    , citesDecoder
    , clean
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
    , mayOf
    , maybeCorrectionDecoder
    , maybeTruthDecoder
    , reasonForm
    , retire
    , rowFetch
    , standing
    , storyDecoder
    , storyFetch
    , stripView
    , truthDecoder
    , wrongId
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

    -- The open dispute's correction thread (the server's; Nothing: none)
    , correctionThread : Maybe Int

    -- What this reader may do with it, as the server decides (`may`);
    -- Nothing where the wire does not say (a thread's lines)
    , may : Maybe May
    }


{-| What the reader may do with a truth now, as the server's doors decide
it (`may` on the people's wire): the client draws only these.
-}
type alias May =
    { confirm : Bool
    , dispute : Bool
    , dismiss : Bool
    , keep : Bool
    , withdraw : Bool
    , pin : Bool
    , unpin : Bool
    , retire : Bool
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
    , confirmedAt : Maybe Int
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
        (D.oneOf [ D.at [ "by", "name" ] D.string, D.succeed "An agent" ])
        (D.field "reason" D.string)
        (optional "at_ms" D.int 0)


{-| A list whose broken items are left out rather than failing it.
-}
tolerantList : Decoder a -> Decoder (List a)
tolerantList item =
    D.oneOf
        [ D.list (D.oneOf [ D.map Just item, D.succeed Nothing ]) |> D.map (List.filterMap identity)
        , D.succeed []
        ]


{-| How often agents read it: what the wire says of `cites`, `gets` and
`finds`, each 0 when absent or not a number.
-}
readsDecoder : Decoder Int
readsDecoder =
    let
        part name =
            D.oneOf [ D.field name D.int, D.succeed 0 ]
    in
    D.oneOf [ D.map3 (\c g f -> c + g + f) (part "cites") (part "gets") (part "finds"), D.succeed 0 ]


mayDecoder : Decoder May
mayDecoder =
    let
        flag name =
            D.oneOf [ D.field name D.bool, D.succeed False ]
    in
    D.map8 May (flag "confirm") (flag "dispute") (flag "dismiss") (flag "keep") (flag "withdraw") (flag "pin") (flag "unpin") (flag "retire")


{-| A message's `truth`: a malformed or newer-shaped one is absent (the
line then draws as its words), never a failed message.
-}
maybeTruthDecoder : Decoder (Maybe Truth)
maybeTruthDecoder =
    D.oneOf [ D.nullable truthDecoder, D.succeed Nothing ]


{-| A message's `cites`: each one that cannot be read is left out.
-}
citesDecoder : Decoder (List Cite)
citesDecoder =
    tolerantList citeDecoder


{-| A thread read's `correction`: one that cannot be read is absent.
-}
maybeCorrectionDecoder : Decoder (Maybe Correction)
maybeCorrectionDecoder =
    D.oneOf [ D.nullable correctionDecoder, D.succeed Nothing ]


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
            , correctionThread = Nothing
            , may = Nothing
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
                    (D.oneOf [ D.field "confirmed" (D.nullable confirmedDecoder), D.succeed Nothing ])
                    (optional "reviewed" D.bool False)
                    (D.oneOf [ D.field "asked_in" (D.nullable (D.at [ "by", "name" ] D.string)), D.succeed Nothing ])
                    (optional "thread_id" (D.nullable D.int) Nothing)
                    (optional "created_at_ms" D.int 0)
                    (optional "confirmed_at_ms" (D.nullable D.int) Nothing)
                    (D.oneOf
                        [ D.field "confirmed_by"
                            (D.nullable
                                (D.map2 (\n r -> { name = n, role = r })
                                    (D.oneOf [ D.field "name" D.string, D.succeed "Someone" ])
                                    (D.oneOf [ D.field "role" D.string, D.succeed "" ])
                                )
                            )
                        , D.succeed Nothing
                        ]
                    )
                    (optional "replaces" (D.nullable D.int) Nothing)
            )
        |> D.andThen
            (\t ->
                D.map7
                    (\replacedBy ended reason flags reads correction may ->
                        { t | replacedBy = replacedBy, endedAt = ended, retiredReason = reason, flags = flags, reads = reads, correctionThread = correction, may = may }
                    )
                    (optional "replaced_by" (D.nullable D.int) Nothing)
                    (optional "ended_at_ms" (D.nullable D.int) Nothing)
                    (optional "retired_reason" (D.nullable D.string) Nothing)
                    (D.oneOf [ D.field "flags" (tolerantList flagDecoder), D.succeed [] ])
                    (D.oneOf [ D.field "reads" readsDecoder, D.succeed 0 ])
                    (D.oneOf [ D.field "correction_thread_id" (D.nullable D.int), D.succeed Nothing ])
                    (D.oneOf [ D.field "may" (D.map Just mayDecoder), D.succeed Nothing ])
            )


citeDecoder : Decoder Cite
citeDecoder =
    D.map8 Cite
        (D.field "id" D.int)
        (D.field "line" D.string)
        (D.field "state" D.string)
        (D.oneOf [ D.field "author" whoDecoder, D.succeed { kind = "deployer", name = "Agent" } ])
        (optional "created_at_ms" D.int 0)
        (D.oneOf [ D.field "confirmed" (D.nullable confirmedDecoder), D.succeed Nothing ])
        (D.oneOf [ D.field "reviewed" D.bool, D.succeed False ])
        (D.oneOf [ D.field "confirmed_at_ms" (D.nullable D.int), D.succeed Nothing ])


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


{-| One truth alone (`GET truths/:id?part=truth`): what a list patches a
row with, without the story.
-}
rowFetch : Config -> Int -> (Result Api.Error Truth -> msg) -> Cmd msg
rowFetch config truthId toMsg =
    Api.get config (config.apiBase ++ "/truths/" ++ String.fromInt truthId ++ "?part=truth") (D.field "truth" truthDecoder) toMsg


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


{-| A truth's words as they are drawn: the characters that can reorder or
hide text (bidirectional controls, zero-width and invisible characters,
tag characters, blank fillers) or strike it through (combining overlays)
left out, and line and paragraph separators made spaces, so a line cannot
pass for another. The server stores what it stores; this is only what is
shown.
-}
clean : String -> String
clean words =
    words
        |> String.map
            (\c ->
                if Char.toCode c == 0x2028 || Char.toCode c == 0x2029 then
                    ' '

                else
                    c
            )
        |> String.filter (\c -> not (hidden (Char.toCode c)))


hidden : Int -> Bool
hidden code =
    (code >= 0x200B && code <= 0x200F)
        || (code >= 0x202A && code <= 0x202E)
        || (code >= 0x2060 && code <= 0x2069)
        || (code >= 0x0334 && code <= 0x0338)
        || (code >= 0x000E0000 && code <= 0x000E007F)
        || List.member code [ 0xFEFF, 0xAD, 0x061C, 0x034F, 0x180E, 0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800 ]


{-| "The agent" (the main agent), "Bo's agent" (a builder: the server's
name) or "Starter".
-}
authorWords : Who -> String
authorWords who =
    case who.kind of
        "deployer" ->
            "The agent"

        _ ->
            clean who.name


{-| Whether a builder wrote it: its text always goes with its author.
-}
byBuilder : { a | author : Who } -> Bool
byBuilder t =
    t.author.kind == "builder"


{-| Where a truth stands with people: `unreviewed` (a builder's no owner
has confirmed), `unconfirmed` (nobody has) or `confirmed`; with `long`,
how long ago ("confirmed just now", "confirmed 3 h", "confirmed 9 d").
-}
confirmation : Int -> Bool -> { a | author : Who, confirmed : Maybe Confirmed, reviewed : Bool, confirmedAt : Maybe Int } -> ( String, String )
confirmation now long t =
    if byBuilder t && not t.reviewed then
        ( "is-unreviewed", "unreviewed" )

    else
        case t.confirmed of
            Nothing ->
                ( "is-unconfirmed", "unconfirmed" )

            Just c ->
                ( "is-confirmed"
                , if not long then
                    "confirmed"

                  else if c.days >= 1 then
                    "confirmed " ++ String.fromInt c.days ++ " d"

                  else
                    case t.confirmedAt |> Maybe.map (ageWords now) of
                        Just "" ->
                            "confirmed today"

                        Just "just now" ->
                            "confirmed just now"

                        Just words ->
                            "confirmed " ++ words

                        Nothing ->
                            "confirmed today"
                )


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


{-| What the reader may do with a truth: the server's `may` where the wire
says it; where it does not (a thread's lines), only what any role-holder
may ask of a live truth (dispute it, confirm it), the doors deciding.
-}
mayOf : Truth -> May
mayOf t =
    case t.may of
        Just m ->
            m

        Nothing ->
            { confirm = isLive t, dispute = isLive t, dismiss = False, keep = False, withdraw = False, pin = False, unpin = False, retire = False }


mayConfirm : Truth -> Bool
mayConfirm t =
    (mayOf t).confirm



-- A REASON, INLINE ("Wrong?", Retire)


{-| A short reason asked for in place (never a dialog): a labelled box,
the send and Cancel, how many characters are left near the limit, and the
server's refusal in a line kept for it (two lines' room, so nothing moves
when it appears). Escape cancels; the page moves the focus in on open and
back to the control that opened it.
-}
reasonForm :
    { key : String
    , label : String
    , placeholder : String
    , limit : Int
    , value : String
    , busy : Bool
    , error : Maybe String
    , send : String
    , note : Maybe String
    , onInput : String -> msg
    , onSend : msg
    , onCancel : msg
    }
    -> Html msg
reasonForm f =
    let
        left =
            f.limit - String.length f.value

        escape =
            E.preventDefaultOn "keydown"
                (D.field "key" D.string
                    |> D.andThen
                        (\k ->
                            if k == "Escape" then
                                D.succeed ( f.onCancel, True )

                            else
                                D.fail "other"
                        )
                )
    in
    Html.form [ class "ws-ask", id ("ws-ask-" ++ f.key), E.onSubmit f.onSend, escape ]
        [ Html.div [ class "ws-ask-head" ]
            [ Html.label [ class "ws-ask-label", A.for ("ws-ask-input-" ++ f.key) ] [ Html.text f.label ]
            , Html.span [ class "ws-ask-left", A.attribute "aria-live" "polite" ]
                [ Html.text
                    (if left <= f.limit // 10 then
                        String.fromInt (max 0 left) ++ " left"

                     else
                        ""
                    )
                ]
            ]
        , Html.input
            [ id ("ws-ask-input-" ++ f.key)
            , class "ws-ask-input"
            , A.value f.value
            , A.maxlength f.limit
            , A.placeholder f.placeholder
            , A.attribute "autocomplete" "off"
            , A.attribute "aria-describedby" ("ws-ask-error-" ++ f.key)
            , A.attribute "aria-invalid"
                (if f.error /= Nothing then
                    "true"

                 else
                    "false"
                )
            , E.onInput f.onInput
            ]
            []
        , Html.div [ class "ws-ask-row" ]
            [ Html.button
                [ A.type_ "submit"
                , class "ws-agent-btn is-primary ws-ask-send"
                , classList [ ( "is-busy", f.busy ) ]
                , A.attribute "aria-disabled"
                    (if f.busy then
                        "true"

                     else
                        "false"
                    )
                ]
                [ Html.text f.send ]
            , Html.button [ A.type_ "button", class "ws-agent-btn", E.onClick f.onCancel ] [ Html.text "Cancel" ]
            ]
        , Html.p [ class "ws-ask-error", id ("ws-ask-error-" ++ f.key), A.attribute "role" "status" ]
            [ Html.text (Maybe.withDefault "" f.error) ]
        , case f.note of
            Just words ->
                Html.p [ class "ws-ask-note" ] [ Html.text words ]

            Nothing ->
                Html.text ""
        ]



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


{-| The id of a "Wrong?" control (the focus comes back to it).
-}
wrongId : String -> Int -> String
wrongId at truthId =
    "ws-wrong-" ++ at ++ "-" ++ String.fromInt truthId


{-| The reason's box, under the truth.
-}
askView : AskConfig msg -> Ask -> Html msg
askView cfg ask =
    reasonForm
        { key = ask.at ++ "-" ++ String.fromInt ask.truthId
        , label = "What is wrong with it?"
        , placeholder = "A short reason (optional)"
        , limit = 2000
        , value = ask.reason
        , busy = ask.busy
        , error = ask.error
        , send = "Dispute"
        , note = Just "The agents stop reading it at once, and a thread opens to correct it."
        , onInput = cfg.onReason
        , onSend = cfg.onSend
        , onCancel = cfg.onCancel
        }


{-| The "Wrong?" control: it keeps its room whether it is offered or not,
so a line never moves as its truth changes state.
-}
wrongButton : { offered : Bool, at : String, truthId : Int, label : String, onWrong : msg, open : Bool } -> Html msg
wrongButton w =
    if w.offered then
        Html.button
            [ A.type_ "button"
            , class "ws-wrong"
            , id (wrongId w.at w.truthId)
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
    , thread : Int -> String
    , correction : Int -> Maybe String
    , now : Int
    , mayDispute : Bool
    , ask : Maybe Ask
    , onWrong : String -> Int -> msg
    , askConfig : AskConfig msg
    }


{-| What a truth that is no longer live says instead of its confirmation,
and where it leads: being corrected (its correction thread, as the server
names it, else its own page), replaced by another (that one's page),
retired.
-}
endedWords : { href : Int -> String, thread : Int -> String, correction : Int -> Maybe String } -> { a | id : Int, state : String } -> Maybe Int -> Maybe Int -> Maybe (Html msg)
endedWords cfg t replacedBy correctionThread =
    case t.state of
        "disputed" ->
            Just
                (Html.a
                    [ class "ws-truth-state is-disputed"
                    , A.href
                        (case correctionThread of
                            Just thread ->
                                cfg.thread thread

                            Nothing ->
                                cfg.correction t.id |> Maybe.withDefault (cfg.href t.id)
                        )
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


{-| Where it stands: its end (with its link) or its confirmation.
-}
standing : { href : Int -> String, thread : Int -> String, correction : Int -> Maybe String, now : Int } -> Bool -> Truth -> Html msg
standing cfg long t =
    case endedWords { href = cfg.href, thread = cfg.thread, correction = cfg.correction } t t.replacedBy t.correctionThread of
        Just ended ->
            ended

        Nothing ->
            let
                ( stateClass, stateWords ) =
                    confirmation cfg.now long t
            in
            Html.span [ class ("ws-truth-state " ++ stateClass) ] [ Html.text stateWords ]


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

        meta =
            [ Html.span [ class "ws-truth-verb" ] [ Html.text verb ] ]
                ++ List.concatMap (\w -> [ dot, Html.text w ])
                    ([ authorWords t.author ] ++ List.map clean t.tags ++ List.filter ((/=) "") [ ageWords cfg.now t.createdAt ])
                ++ [ dot, standing { href = cfg.href, thread = cfg.thread, correction = cfg.correction, now = cfg.now } False t ]
    in
    Html.div
        [ class "ws-truth"
        , classList [ ( "is-struck", not (isLive t) ) ]
        , id ("ws-truth-" ++ String.fromInt where_.messageId)
        , A.attribute "data-truth" (String.fromInt t.id)
        , A.attribute "data-msg-id" (String.fromInt where_.messageId)
        ]
        [ Html.div [ class "ws-truth-row" ]
            [ Html.span [ class "ws-truth-mark", A.attribute "aria-hidden" "true" ] [ Icon.icon "bookmark-solid" Icon.S16 ]
            , Html.div [ class "ws-truth-main" ]
                [ Html.a [ class "ws-truth-line", A.href (cfg.href t.id) ] [ Html.text (clean t.line) ]
                , Html.p [ class "ws-truth-meta" ] meta
                ]
            , wrongButton { offered = cfg.mayDispute && isLive t, at = at, truthId = t.id, label = clean t.line, onWrong = cfg.onWrong at t.id, open = asking /= Nothing }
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
    , thread : Int -> String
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
each (who wrote it when a builder did, its age and where it stands,
"Wrong?"). The row keeps its height open or shut; the list opens under it.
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
                    confirmation cfg.now True c

                status =
                    case endedWords { href = cfg.href, thread = cfg.thread, correction = cfg.correction } c Nothing Nothing of
                        Just ended ->
                            ended

                        Nothing ->
                            Html.span [ class ("ws-truth-state " ++ stateClass) ] [ Html.text stateWords ]

                parts =
                    (if byBuilder c then
                        [ Html.text (authorWords c.author) ]

                     else
                        []
                    )
                        ++ (if ageWords cfg.now c.createdAt == "" then
                                []

                            else
                                [ Html.text (ageWords cfg.now c.createdAt) ]
                           )
                        ++ [ status ]
            in
            Html.li [ class "ws-cited-item", classList [ ( "is-struck", not (isLive c) ) ], A.attribute "data-truth" (String.fromInt c.id) ]
                [ Html.div [ class "ws-truth-row" ]
                    [ Html.div [ class "ws-truth-main" ]
                        [ Html.a [ class "ws-truth-line", A.href (cfg.href c.id) ] [ Html.text (clean c.line) ]
                        , Html.p [ class "ws-truth-meta" ] (List.intersperse dot parts)
                        ]
                    , wrongButton { offered = cfg.mayDispute && isLive c, at = at, truthId = c.id, label = clean c.line, onWrong = cfg.onWrong at c.id, open = asking /= Nothing }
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
    , error : Maybe String
    }


{-| Over a new thread: "The agent reads 12 truths first", a disclosure
opening to the pinned lines (an owner may unpin each; a builder's says
whose, and that it is unreviewed while it is). Nothing while none is
pinned, unless reading them failed (then the server's sentence).
-}
stripView : StripConfig msg -> List Truth -> Html msg
stripView cfg pinned =
    let
        n =
            List.length pinned

        errorLine =
            Html.p [ class "ws-strip-error", id "ws-strip-error", A.attribute "role" "status" ] [ Html.text (Maybe.withDefault "" cfg.error) ]
    in
    if n == 0 && cfg.error == Nothing then
        Html.text ""

    else if n == 0 then
        Html.section [ class "ws-strip", id "ws-strip", A.attribute "aria-label" "Always read" ] [ errorLine ]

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
                                [ Html.a [ class "ws-strip-line", A.href (cfg.href t.id) ]
                                    [ Html.span [ class "ws-strip-words-line" ] [ Html.text (clean t.line) ]
                                    , if byBuilder t then
                                        Html.span [ class "ws-strip-by" ]
                                            [ Html.text (authorWords t.author)
                                            , if t.reviewed then
                                                Html.text ""

                                              else
                                                Html.span [ class "ws-truth-state is-unreviewed" ] [ Html.text " · unreviewed" ]
                                            ]

                                      else
                                        Html.text ""
                                    ]
                                , if cfg.owner then
                                    Html.button
                                        [ A.type_ "button"
                                        , class "ws-strip-unpin"
                                        , id ("ws-unpin-" ++ String.fromInt t.id)
                                        , A.attribute "aria-label" ("Unpin " ++ clean t.line)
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
            , if cfg.error /= Nothing then
                errorLine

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
Withdraw (the person who disputed it), as the server's `may` says.
Resolved, the stamp says how. A refusal stands beside the button, in the
foot's own height.
-}
correctionView : CorrectionConfig msg -> Correction -> Html msg
correctionView cfg c =
    let
        t =
            c.truth

        open =
            t.state == "disputed"

        keepLabel =
            case t.may of
                Just may ->
                    if may.withdraw then
                        Just "Withdraw"

                    else if may.keep then
                        Just "Keep it"

                    else
                        Nothing

                Nothing ->
                    -- A server before `may`: as its doors decide.
                    if (c.dispute |> Maybe.andThen .openedId) == Just cfg.me then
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
                ++ (if byBuilder t && not t.reviewed then
                        [ dot, Html.span [ class "ws-truth-state is-unreviewed" ] [ Html.text "unreviewed" ] ]

                    else
                        []
                   )
                ++ (case t.askedBy of
                        Just name ->
                            [ dot, Html.text ("asked in a message by " ++ clean name) ]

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
        , Html.h3 [ class "ws-correction-line" ] [ Html.a [ A.href (cfg.href t.id) ] [ Html.text (clean t.line) ] ]
        , if open then
            Html.p [ class "ws-withheld" ] [ Icon.icon "lock-closed" Icon.S12, Html.text "Withheld from agents" ]

          else
            Html.text ""
        , case c.dispute of
            Just d ->
                Html.p [ class "ws-correction-meta" ]
                    [ Html.text "Disputed by "
                    , Html.strong [] [ Html.text (clean d.openedName) ]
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
                        , Html.dd [] [ Html.a [ A.href (cfg.href l.id) ] [ Html.text (Maybe.map clean l.line |> Maybe.withDefault ("#" ++ String.fromInt l.id)) ] ]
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
                    [ Html.p [ class "ws-correction-error", id "ws-correction-error", A.attribute "role" "status" ] [ Html.text (Maybe.withDefault "" cfg.error) ]
                    , case keepLabel of
                        Just label ->
                            Html.button
                                [ A.type_ "button"
                                , class "ws-hold"
                                , id "ws-keep"
                                , classList [ ( "is-busy", cfg.busy ) ]
                                , A.attribute "aria-disabled"
                                    (if cfg.busy then
                                        "true"

                                     else
                                        "false"
                                    )
                                , A.attribute "aria-describedby" "ws-correction-error"
                                , E.onClick cfg.onKeep
                                ]
                                [ Html.text label ]

                        Nothing ->
                            Html.p [ class "ws-card-wait" ] [ Html.text "Say why below; the agent proposes the fix." ]
                    ]
            )
        ]
