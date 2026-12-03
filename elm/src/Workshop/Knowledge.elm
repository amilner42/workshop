module Workshop.Knowledge exposing
    ( Context
    , Model
    , Msg(..)
    , Tab(..)
    , columnView
    , detailView
    , init
    , refresh
    , show
    , tabs
    , title
    , update
    )

{-| The Knowledge tab (`<pageBase>/knowledge`) and one truth's page
(`<pageBase>/knowledge/<id>`): what the agents read, as people see it
(docs/workshop.md, "Truths", "The wire: people").

The list: a search, the tags, and five tabs: Live (newest first), Verify
these (live, the most read first: confirm what still holds), Unreviewed
(builders' truths no owner has confirmed), Disputed and flagged, Ended.
Each row is the line (a link to its page), who wrote it when a builder
did, its tags, how often it was read, its age and where it stands, and
Confirm where the server says the reader may (`may`).

A truth's page: the line, when to use it, its body, where it came from,
what the reader may do (Confirm, Wrong?, Pin or Unpin and Retire, each as
the server's `may` says), its open flags with their reasons (Dismiss), its
disputes, its history, its pointers out and in, the truths often used
beside it, and the threads that cited it.

Live: a truth that changes is read again and patched where it stands; a
change the list has no row for is counted ("N new or changed") and shown
only when the reader asks, so nothing moves under them. It never
navigates by itself: a dispute answers with its correction thread's
address for the page to go to.

-}

import Html exposing (Html)
import Html.Attributes as A exposing (class, classList, id)
import Html.Events as E
import Html.Keyed as Keyed
import Json.Decode as D
import Time
import Workshop.Config exposing (Config)
import Workshop.Http as Api
import Workshop.Icon as Icon
import Workshop.Releases as R
import Workshop.Route as Route
import Workshop.Text as Text
import Workshop.Truth as T exposing (Truth)


{-| What the page tells the pane: who reads, the time, where things are,
and how to move the focus (the page's port).
-}
type alias Context =
    { config : Config
    , role : String
    , now : Int
    , zone : Time.Zone
    , threadTitle : Int -> Maybe String
    , correction : Int -> Maybe String
    , focus : String -> Cmd Msg
    }


type Tab
    = Live
    | Verify
    | Unreviewed
    | Flagged
    | Ended


{-| The tabs in order, with their keys and names.
-}
tabs : List ( Tab, String, String )
tabs =
    [ ( Live, "live", "Live" )
    , ( Verify, "verify", "Verify these" )
    , ( Unreviewed, "unreviewed", "Unreviewed" )
    , ( Flagged, "flagged", "Disputed and flagged" )
    , ( Ended, "ended", "Ended" )
    ]


params : Tab -> { state : String, sort : String }
params tab =
    case tab of
        Live ->
            { state = "live", sort = "recent" }

        Verify ->
            { state = "live", sort = "read" }

        Unreviewed ->
            { state = "unreviewed", sort = "recent" }

        Flagged ->
            { state = "flagged", sort = "recent" }

        Ended ->
            { state = "ended", sort = "recent" }


type Load a
    = Waiting
    | Got a
    | Failed String


type alias Retiring =
    { reason : String
    , busy : Bool
    , error : Maybe String
    }


type alias Model =
    { tab : Tab
    , query : String
    , searched : String
    , tag : Maybe String
    , list : Load T.Listing
    , more : Maybe Int
    , loadingMore : Bool
    , moreError : Maybe String
    , asked : Int

    -- Truths the lobby told of that the list has no row for, each once,
    -- in a state the open tab can show: shown only when the reader asks
    -- ("N new or changed")
    , fresh : List Int
    , truth : Maybe Int
    , story : Load T.Story
    , ask : Maybe T.Ask
    , retiring : Maybe Retiring
    , acting : Maybe Int

    -- A refused act, on the row or the page whose control was used
    , refused : Maybe ( Int, String )
    }


type Msg
    = PickTab Tab
    | TabKey String
    | Typed String
    | Searched
    | PickTag (Maybe String)
    | GotList Int (Result Api.Error T.Listing)
    | More
    | GotMore Int (Result Api.Error T.Listing)
    | GotStory Int (Result Api.Error T.Story)
    | GotOne Int (Result Api.Error Truth)
    | ShowFresh
    | RetryList
    | Act Int String
    | Acted Int (Result Api.Error Truth)
    | Wrong String Int
    | AskReason String
    | AskSend
    | AskCancel
    | Disputed (Result Api.Error Int)
    | StartRetire
    | RetireReason String
    | RetireSend
    | RetireCancel
    | Retired (Result Api.Error Truth)


{-| The pane, on the list (`Nothing`) or a truth's page.
-}
init : Context -> Maybe Int -> ( Model, Cmd Msg )
init ctx truth =
    let
        model =
            { tab = Live
            , query = ""
            , searched = ""
            , tag = Nothing
            , list = Waiting
            , more = Nothing
            , loadingMore = False
            , moreError = Nothing
            , asked = 1
            , fresh = []
            , truth = Nothing
            , story = Waiting
            , ask = Nothing
            , retiring = Nothing
            , acting = Nothing
            , refused = Nothing
            }

        ( shown, cmd ) =
            show ctx truth model
    in
    ( shown, Cmd.batch [ fetchList ctx model, cmd ] )


{-| Another Knowledge address while the pane is up: the list keeps what it
had; a truth's page asks for its story.
-}
show : Context -> Maybe Int -> Model -> ( Model, Cmd Msg )
show ctx truth model =
    if truth == model.truth then
        ( model, Cmd.none )

    else
        case truth of
            Just id ->
                ( { model | truth = truth, story = Waiting, ask = Nothing, retiring = Nothing, refused = Nothing }
                , T.storyFetch ctx.config id (GotStory id)
                )

            Nothing ->
                ( { model | truth = Nothing, ask = Nothing, retiring = Nothing, refused = Nothing }, Cmd.none )


{-| A truth changed somewhere (the lobby's `truth` line: its id and its
state now): a row of the list is read again (the truth alone, not its
story) and patched where it stands (pages loaded with More stay, nothing
moves); a truth the list has no row for is counted once, when its state
is one the open tab can show, and shown when the reader asks; its page is
read again when it is the one shown.
-}
refresh : Context -> Int -> String -> Model -> ( Model, Cmd Msg )
refresh ctx truthId state model =
    let
        listed =
            case model.list of
                Got l ->
                    List.any (\t -> t.id == truthId) l.truths

                _ ->
                    False

        loaded =
            case model.list of
                Got _ ->
                    True

                _ ->
                    False
    in
    ( { model
        | fresh =
            if loaded && not listed && shows model.tab state && not (List.member truthId model.fresh) then
                truthId :: model.fresh

            else
                model.fresh
      }
    , Cmd.batch
        [ if listed then
            T.rowFetch ctx.config truthId (GotOne truthId)

          else
            Cmd.none
        , if model.truth == Just truthId then
            T.storyFetch ctx.config truthId (GotStory truthId)

          else
            Cmd.none
        ]
    )


{-| Whether a truth in `state` may be on `tab` (the lobby says no more:
an active truth may or may not be a builder's unreviewed one, flagged).
-}
shows : Tab -> String -> Bool
shows tab state =
    case tab of
        Flagged ->
            state == "disputed" || state == "active"

        Ended ->
            state == "replaced" || state == "retired"

        _ ->
            state == "active"


fetchList : Context -> Model -> Cmd Msg
fetchList ctx model =
    let
        p =
            params model.tab
    in
    T.fetch ctx.config { state = p.state, sort = p.sort, q = model.searched, tag = model.tag, before = Nothing } (GotList model.asked)


{-| The list asked again from its top: a new tab, search or tag, or the
reader asking for what changed.
-}
relist : Context -> Model -> ( Model, Cmd Msg )
relist ctx model =
    let
        next =
            { model | asked = model.asked + 1, list = Waiting, more = Nothing, loadingMore = False, moreError = Nothing, fresh = [], ask = Nothing, refused = Nothing }
    in
    ( next, fetchList ctx next )


{-| The browser tab's title.
-}
title : Model -> String
title model =
    case model.truth of
        Just id ->
            "Truth #" ++ String.fromInt id

        Nothing ->
            "Knowledge"


{-| `Just path`: the page goes there (a dispute's correction thread).
-}
update : Context -> Msg -> Model -> ( Model, Cmd Msg, Maybe String )
update ctx msg model =
    case msg of
        PickTab tab ->
            if tab == model.tab then
                ( model, Cmd.none, Nothing )

            else
                relist ctx { model | tab = tab } |> stay

        TabKey key ->
            let
                keys =
                    List.map (\( t, _, _ ) -> t) tabs

                at =
                    indexOf model.tab keys

                n =
                    List.length keys

                to =
                    case key of
                        "ArrowRight" ->
                            Just (modBy n (at + 1))

                        "ArrowLeft" ->
                            Just (modBy n (at - 1))

                        "Home" ->
                            Just 0

                        "End" ->
                            Just (n - 1)

                        _ ->
                            Nothing
            in
            case to |> Maybe.andThen (\i -> List.drop i keys |> List.head) of
                Just tab ->
                    let
                        ( m, c ) =
                            if tab == model.tab then
                                ( model, Cmd.none )

                            else
                                relist ctx { model | tab = tab }
                    in
                    ( m, Cmd.batch [ c, ctx.focus ("ws-kn-tab-" ++ tabKey tab) ], Nothing )

                Nothing ->
                    ( model, Cmd.none, Nothing )

        Typed words ->
            ( { model | query = words }, Cmd.none, Nothing )

        Searched ->
            relist ctx { model | searched = String.trim model.query } |> stay

        PickTag tag ->
            relist ctx { model | tag = tag } |> stay

        ShowFresh ->
            relist ctx model |> stay

        GotList n (Ok listing) ->
            if n /= model.asked then
                ( model, Cmd.none, Nothing )

            else
                ( { model | list = Got listing, more = listing.more }, Cmd.none, Nothing )

        GotList n (Err e) ->
            if n /= model.asked then
                ( model, Cmd.none, Nothing )

            else
                ( { model | list = Failed (Api.errorMessage e) }, Cmd.none, Nothing )

        RetryList ->
            relist ctx model |> stay

        More ->
            case ( model.more, model.loadingMore ) of
                ( Just before, False ) ->
                    let
                        p =
                            params model.tab
                    in
                    ( { model | loadingMore = True, moreError = Nothing }
                    , T.fetch ctx.config { state = p.state, sort = p.sort, q = model.searched, tag = model.tag, before = Just before } (GotMore model.asked)
                    , Nothing
                    )

                _ ->
                    ( model, Cmd.none, Nothing )

        GotMore n (Ok listing) ->
            if n /= model.asked then
                ( model, Cmd.none, Nothing )

            else
                case model.list of
                    Got l ->
                        ( { model
                            | list = Got { l | truths = l.truths ++ List.filter (\t -> not (List.any (\o -> o.id == t.id) l.truths)) listing.truths }
                            , more = listing.more
                            , loadingMore = False
                          }
                        , Cmd.none
                        , Nothing
                        )

                    _ ->
                        ( { model | loadingMore = False }, Cmd.none, Nothing )

        GotMore n (Err e) ->
            if n /= model.asked then
                ( model, Cmd.none, Nothing )

            else
                ( { model | loadingMore = False, moreError = Just (Api.errorMessage e) }, Cmd.none, Nothing )

        GotStory id result ->
            if model.truth /= Just id then
                ( model, Cmd.none, Nothing )

            else
                case result of
                    Ok story ->
                        ( replace story.truth { model | story = Got story }, Cmd.none, Nothing )

                    Err e ->
                        ( { model
                            | story =
                                Failed
                                    (if Api.errorCode e == "not_found" then
                                        "No truth with that number."

                                     else
                                        Api.errorMessage e
                                    )
                          }
                        , Cmd.none
                        , Nothing
                        )

        GotOne _ (Ok truth) ->
            ( replace truth model, Cmd.none, Nothing )

        GotOne _ (Err _) ->
            -- Gone or unreadable now: the row stays as it was.
            ( model, Cmd.none, Nothing )

        Act truthId what ->
            if model.acting /= Nothing then
                ( model, Cmd.none, Nothing )

            else
                ( { model | acting = Just truthId, refused = Nothing }, T.act ctx.config truthId what (Acted truthId), Nothing )

        Acted _ (Ok truth) ->
            ( replace truth { model | acting = Nothing }, Cmd.none, Nothing )

        Acted truthId (Err e) ->
            ( { model | acting = Nothing, refused = Just ( truthId, Api.errorMessage e ) }, Cmd.none, Nothing )

        Wrong at truthId ->
            case model.ask of
                Just a ->
                    if a.truthId == truthId && a.at == at then
                        ( { model | ask = Nothing }, ctx.focus (T.wrongId at truthId), Nothing )

                    else
                        opened ctx at truthId model

                Nothing ->
                    opened ctx at truthId model

        AskReason words ->
            ( { model | ask = Maybe.map (\a -> { a | reason = words }) model.ask }, Cmd.none, Nothing )

        AskCancel ->
            ( { model | ask = Nothing }
            , case model.ask of
                Just a ->
                    ctx.focus (T.wrongId a.at a.truthId)

                Nothing ->
                    Cmd.none
            , Nothing
            )

        AskSend ->
            case model.ask of
                Just a ->
                    if a.busy then
                        ( model, Cmd.none, Nothing )

                    else
                        ( { model | ask = Just { a | busy = True, error = Nothing } }, T.dispute ctx.config a.truthId a.reason Disputed, Nothing )

                Nothing ->
                    ( model, Cmd.none, Nothing )

        Disputed (Ok threadId) ->
            ( { model | ask = Nothing }, ctx.focus "ws-input", Just (Route.toPath ctx.config.pageBase (Route.Thread threadId)) )

        Disputed (Err e) ->
            ( { model | ask = Maybe.map (\a -> { a | busy = False, error = Just (Api.errorMessage e) }) model.ask }, Cmd.none, Nothing )

        StartRetire ->
            ( { model | retiring = Just { reason = "", busy = False, error = Nothing }, ask = Nothing }, ctx.focus "ws-ask-input-retire", Nothing )

        RetireReason words ->
            ( { model | retiring = Maybe.map (\r -> { r | reason = words }) model.retiring }, Cmd.none, Nothing )

        RetireCancel ->
            ( { model | retiring = Nothing }, ctx.focus "ws-truth-retire", Nothing )

        RetireSend ->
            case ( model.retiring, model.truth ) of
                ( Just r, Just id ) ->
                    if r.busy then
                        ( model, Cmd.none, Nothing )

                    else if String.trim r.reason == "" then
                        ( { model | retiring = Just { r | error = Just "Say why it is retired." } }, Cmd.none, Nothing )

                    else
                        ( { model | retiring = Just { r | busy = True, error = Nothing } }, T.retire ctx.config id r.reason Retired, Nothing )

                _ ->
                    ( model, Cmd.none, Nothing )

        Retired (Ok truth) ->
            -- Retire is gone with the truth's life: the focus on its card.
            ( replace truth { model | retiring = Nothing }, ctx.focus "ws-truth-card", Nothing )

        Retired (Err e) ->
            ( { model | retiring = Maybe.map (\r -> { r | busy = False, error = Just (Api.errorMessage e) }) model.retiring }, Cmd.none, Nothing )


stay : ( Model, Cmd Msg ) -> ( Model, Cmd Msg, Maybe String )
stay ( m, c ) =
    ( m, c, Nothing )


opened : Context -> String -> Int -> Model -> ( Model, Cmd Msg, Maybe String )
opened ctx at truthId model =
    ( { model | ask = Just { at = at, truthId = truthId, reason = "", busy = False, error = Nothing }, retiring = Nothing }
    , ctx.focus ("ws-ask-input-" ++ at ++ "-" ++ String.fromInt truthId)
    , Nothing
    )


indexOf : a -> List a -> Int
indexOf x xs =
    xs
        |> List.indexedMap Tuple.pair
        |> List.filter (\( _, y ) -> y == x)
        |> List.head
        |> Maybe.map Tuple.first
        |> Maybe.withDefault 0


tabKey : Tab -> String
tabKey tab =
    tabs |> List.filter (\( t, _, _ ) -> t == tab) |> List.head |> Maybe.map (\( _, k, _ ) -> k) |> Maybe.withDefault "live"


{-| A truth as the server answered it now, in the list (where it stands)
and on its page.
-}
replace : Truth -> Model -> Model
replace truth model =
    let
        swap t =
            if t.id == truth.id then
                truth

            else
                t
    in
    { model
        | list =
            case model.list of
                Got l ->
                    Got { l | truths = List.map swap l.truths }

                other ->
                    other
        , story =
            case model.story of
                Got s ->
                    Got { s | truth = swap s.truth }

                other ->
                    other
    }



-- VIEW


{-| The list column: the search, the tags, the five lists and the rows
(the shown truth's row selected).
-}
columnView : Context -> Model -> List (Html Msg)
columnView ctx model =
    listPage ctx model


{-| The detail: the truth picked, or what truths are and what to do.
-}
detailView : Context -> Model -> List (Html Msg)
detailView ctx model =
    case model.truth of
        Just id ->
            truthPage ctx model id

        Nothing ->
            [ Html.div [ class "ws-pane-empty ws-kn-empty-pane", id "ws-kn-pick" ]
                [ Html.div [ class "ws-empty-words" ]
                    [ Html.p [ class "ws-empty-title" ] [ Html.text "Pick a truth to read it" ]
                    , Html.p [] [ Html.text "Truths are short facts the agents save from your threads and read before they work. Confirm the ones that still hold; say Wrong? to one that does not." ]
                    ]
                ]
            ]


href : Context -> Int -> String
href ctx id =
    Route.toPath ctx.config.pageBase (Route.Truth id)


askConfig : T.AskConfig Msg
askConfig =
    { onReason = AskReason, onSend = AskSend, onCancel = AskCancel }


listPage : Context -> Model -> List (Html Msg)
listPage ctx model =
    let
        tags =
            case model.list of
                Got l ->
                    l.tags

                _ ->
                    []
    in
    [ Html.div [ class "ws-col-body ws-kn-log", id "ws-knowledge" ]
        [ Html.div [ class "ws-kn" ]
            [ Html.form [ class "ws-kn-search", A.attribute "role" "search", E.onSubmit Searched ]
                [ Html.label [ class "ws-sr-only", A.for "ws-kn-q" ] [ Html.text "Search truths" ]
                , Icon.icon "magnifying-glass" Icon.S16
                , Html.input
                    [ id "ws-kn-q"
                    , class "ws-kn-input"
                    , A.type_ "search"
                    , A.placeholder "Search truths"
                    , A.value model.query
                    , A.maxlength 200
                    , A.attribute "enterkeyhint" "search"
                    , E.onInput Typed
                    ]
                    []
                ]
            , Html.div [ class "ws-kn-tags ws-scroll-row", id "ws-kn-tags", A.attribute "role" "group", A.attribute "aria-label" "Tags" ]
                (tagChip model Nothing "All"
                    :: List.map (\( t, _ ) -> tagChip model (Just t) (T.clean t)) tags
                )
            , subTabs model
            , Html.div
                [ class "ws-kn-panel"
                , id "ws-kn-panel"
                , A.attribute "role" "tabpanel"
                , A.attribute "aria-labelledby" ("ws-kn-tab-" ++ tabKey model.tab)
                ]
                [ Html.div [ class "ws-kn-note" ]
                    [ Html.span [ class "ws-kn-note-words" ] [ Html.text (tabNote model.tab) ]
                    , if model.fresh /= [] then
                        Html.button [ A.type_ "button", class "ws-link-btn ws-kn-fresh", id "ws-kn-fresh", E.onClick ShowFresh ]
                            [ Html.text (freshCount (List.length model.fresh) ++ " new or changed · Show") ]

                      else
                        Html.span [ class "ws-kn-fresh is-room", A.attribute "aria-hidden" "true" ] []
                    ]
                , rowsView ctx model
                ]
            ]
        ]
    ]


freshCount : Int -> String
freshCount n =
    if n > 99 then
        "99+"

    else
        String.fromInt n


tabNote : Tab -> String
tabNote tab =
    case tab of
        Live ->
            "Newest first. The agents read these."

        Verify ->
            "Most read first. Confirm what still holds."

        Unreviewed ->
            "Written by someone's agent; an owner's confirm makes them reviewed."

        Flagged ->
            "Disputed truths are withheld from agents; flags withhold nothing."

        Ended ->
            "Replaced or retired. Kept as history."


tagChip : Model -> Maybe String -> String -> Html Msg
tagChip model tag label =
    Html.button
        [ A.type_ "button"
        , class "ws-route ws-kn-tag"
        , classList [ ( "is-on", model.tag == tag ) ]
        , A.attribute "aria-pressed"
            (if model.tag == tag then
                "true"

             else
                "false"
            )
        , E.onClick (PickTag tag)
        ]
        [ Html.text label ]


subTabs : Model -> Html Msg
subTabs model =
    let
        keys =
            E.preventDefaultOn "keydown"
                (D.field "key" D.string
                    |> D.andThen
                        (\k ->
                            if List.member k [ "ArrowLeft", "ArrowRight", "Home", "End" ] then
                                D.succeed ( TabKey k, True )

                            else
                                D.fail "other"
                        )
                )
    in
    Html.div [ class "ws-tabs is-sub ws-scroll-row", id "ws-kn-tabs", A.attribute "role" "tablist", A.attribute "aria-label" "Truths" ]
        (List.map
            (\( tab, key, label ) ->
                let
                    on =
                        tab == model.tab
                in
                Html.button
                    [ A.type_ "button"
                    , class "ws-tab"
                    , classList [ ( "is-on", on ) ]
                    , id ("ws-kn-tab-" ++ key)
                    , A.attribute "role" "tab"
                    , A.attribute "aria-selected"
                        (if on then
                            "true"

                         else
                            "false"
                        )
                    , A.attribute "aria-controls" "ws-kn-panel"
                    , A.tabindex
                        (if on then
                            0

                         else
                            -1
                        )
                    , keys
                    , E.onClick (PickTab tab)
                    ]
                    [ Html.span [ class "ws-tab-label" ] [ Html.text label ] ]
            )
            tabs
        )


rowsView : Context -> Model -> Html Msg
rowsView ctx model =
    case model.list of
        Waiting ->
            Html.div [] (List.repeat 4 (Html.div [ class "ws-skel ws-kn-skel" ] []))

        Failed words ->
            Html.div [ class "ws-empty ws-list-empty", id "ws-kn-failed" ]
                [ Html.p [] [ Html.text words ]
                , Html.button [ A.type_ "button", class "ws-older", E.onClick RetryList ] [ Html.text "Retry" ]
                ]

        Got l ->
            if l.truths == [] then
                Html.p [ class "ws-empty ws-kn-empty", id "ws-kn-empty" ]
                    [ Html.text
                        (if model.searched /= "" || model.tag /= Nothing then
                            "No truths match."

                         else
                            case model.tab of
                                Unreviewed ->
                                    "Nothing waits for an owner's review."

                                Flagged ->
                                    "Nothing is disputed or flagged."

                                Ended ->
                                    "No truth has ended yet."

                                _ ->
                                    "No truths yet. Agents save them in threads."
                        )
                    ]

            else
                Html.div []
                    [ Keyed.node "ul" [ class "ws-kn-rows", id "ws-kn-rows" ] (List.map (\t -> ( String.fromInt t.id, row ctx model t )) l.truths)
                    , case model.more of
                        Just _ ->
                            Html.div [ class "ws-kn-more" ]
                                [ Html.button [ A.type_ "button", class "ws-older", id "ws-kn-more", classList [ ( "is-busy", model.loadingMore ) ], E.onClick More ] [ Html.text "More" ]
                                , Html.p [ class "ws-kn-more-error", id "ws-kn-more-error", A.attribute "role" "status" ] [ Html.text (Maybe.withDefault "" model.moreError) ]
                                ]

                        Nothing ->
                            Html.text ""
                    ]


{-| Who wrote it (a builder's name, always with its text), how often the
agents read it, its age and where it stands.
-}
facts : Context -> Truth -> List (Html msg)
facts ctx t =
    let
        age =
            T.ageWords ctx.now t.createdAt

        plain =
            List.filter ((/=) "")
                [ if T.byBuilder t then
                    T.authorWords t.author

                  else
                    ""
                , "read " ++ String.fromInt t.reads
                , if age == "" then
                    ""

                  else
                    age ++ " old"
                ]
    in
    Html.span [ class "ws-kn-fact" ] [ Html.text (String.join " · " plain ++ " · ") ]
        :: T.standing { href = href ctx, thread = \th -> Route.toPath ctx.config.pageBase (Route.Thread th), correction = ctx.correction, now = ctx.now } True t
        :: (if t.flags == [] then
                []

            else
                [ Html.span [ class "ws-kn-fact" ]
                    [ Html.text
                        (" · "
                            ++ String.fromInt (List.length t.flags)
                            ++ (if List.length t.flags == 1 then
                                    " flag"

                                else
                                    " flags"
                               )
                        )
                    ]
                ]
           )


{-| Whether a row offers Confirm: as the server's `may` says, on Verify
these always (re-confirming what still holds is its point); elsewhere only
while it is not settled for the reader (an owner: no owner has confirmed
it; a member: nobody has).
-}
offersConfirm : Context -> Tab -> Truth -> Bool
offersConfirm ctx tab t =
    T.mayConfirm t
        && (tab
                == Verify
                || (if ctx.role == "owner" then
                        not t.reviewed

                    else
                        t.confirmed == Nothing
                   )
           )


row : Context -> Model -> Truth -> Html Msg
row ctx model t =
    let
        busy =
            model.acting == Just t.id

        asking =
            model.ask
                |> Maybe.andThen
                    (\a ->
                        if a.at == "row" && a.truthId == t.id then
                            Just a

                        else
                            Nothing
                    )

        refusal =
            case model.refused of
                Just ( which, words ) ->
                    if which == t.id && model.truth == Nothing then
                        words

                    else
                        ""

                Nothing ->
                    ""
    in
    Html.li [ class "ws-kn-row", classList [ ( "is-struck", not (T.isLive t) ), ( "is-selected", model.truth == Just t.id ) ], id ("ws-kn-row-" ++ String.fromInt t.id) ]
        [ Html.div [ class "ws-kn-row-top" ]
            [ Html.div [ class "ws-kn-main" ]
                [ Html.a [ class "ws-kn-line", A.href (href ctx t.id) ]
                    [ if t.pinned then
                        Html.span [ class "ws-kn-pinned" ] [ Icon.icon "pin" Icon.S12, Html.span [ class "ws-sr-only" ] [ Html.text "Pinned: " ] ]

                      else
                        Html.text ""
                    , Html.span [ class "ws-kn-line-words" ] [ Html.text (T.clean t.line) ]
                    ]
                , Html.p [ class "ws-kn-facts" ]
                    (List.map (\tag -> Html.span [ class "ws-tag-chip" ] [ Html.text (T.clean tag) ]) t.tags
                        ++ [ Html.span [ class "ws-kn-standing" ] (facts ctx t) ]
                    )
                ]
            , Html.div [ class "ws-kn-acts" ]
                [ if model.tab == Verify && (T.mayOf t).dispute then
                    Html.button
                        [ A.type_ "button"
                        , class "ws-wrong"
                        , id (T.wrongId "row" t.id)
                        , A.attribute "aria-label" ("Wrong? " ++ T.clean t.line)
                        , A.attribute "aria-expanded"
                            (if asking /= Nothing then
                                "true"

                             else
                                "false"
                            )
                        , E.onClick (Wrong "row" t.id)
                        ]
                        [ Html.text "Wrong?" ]

                  else
                    Html.text ""
                , confirmSlot { confirmable = offersConfirm ctx model.tab t, busy = busy, truth = t, idPrefix = "ws-kn-confirm-" }
                ]
            ]
        , if refusal == "" then
            Html.text ""

          else
            Html.p [ class "ws-kn-refused", id ("ws-kn-refused-" ++ String.fromInt t.id), A.attribute "role" "status" ] [ Html.text refusal ]
        , case asking of
            Just a ->
                T.askView askConfig a

            Nothing ->
                Html.text ""
        ]


{-| Confirm, or the button's room kept when it is not offered, so the
row's line wraps the same whatever the reader may do.
-}
confirmSlot : { confirmable : Bool, busy : Bool, truth : Truth, idPrefix : String } -> Html Msg
confirmSlot c =
    if c.confirmable then
        Html.button
            [ A.type_ "button"
            , class "ws-agent-btn ws-confirm"
            , id (c.idPrefix ++ String.fromInt c.truth.id)
            , classList [ ( "is-busy", c.busy ) ]
            , A.attribute "aria-label" ("Confirm " ++ T.clean c.truth.line)
            , A.attribute "data-tip" "Still true"
            , A.attribute "aria-disabled"
                (if c.busy then
                    "true"

                 else
                    "false"
                )
            , E.onClick (Act c.truth.id "confirm")
            ]
            [ Icon.icon "check" Icon.S16, Html.text "Confirm" ]

    else
        Html.span [ class "ws-agent-btn ws-confirm is-room", A.attribute "aria-hidden" "true" ] [ Icon.icon "check" Icon.S16, Html.text "Confirm" ]



-- ONE TRUTH


truthPage : Context -> Model -> Int -> List (Html Msg)
truthPage ctx model truthId =
    [ Html.header [ class "ws-head ws-kn-head" ]
        [ Html.a
            [ class "ws-icon-btn ws-back ws-kn-back"
            , id "ws-kn-back"
            , A.href (Route.toPath ctx.config.pageBase Route.Knowledge)
            , A.attribute "aria-label" "Knowledge"
            , A.attribute "data-tip" "Knowledge"
            ]
            [ Icon.icon "chevron-left" Icon.S20 ]
        , Html.div [ class "ws-head-main" ]
            [ Html.h2 [ class "ws-head-title ws-rel-title" ] [ Html.text ("Truth #" ++ String.fromInt truthId) ]
            , Html.div [ class "ws-head-status" ]
                [ Html.span [ class "ws-head-quiet" ]
                    [ Html.text
                        (case model.story of
                            Got s ->
                                "Knowledge · read " ++ String.fromInt s.truth.reads ++ " times"

                            _ ->
                                "Knowledge"
                        )
                    ]
                ]
            ]
        , Html.span [ class "ws-icon-btn is-blank" ] []
        ]
    , Html.div [ class "ws-log ws-kn-log", id "ws-truth-page" ]
        [ Html.div [ class "ws-kn" ]
            (case model.story of
                Waiting ->
                    [ Html.div [ class "ws-skel ws-kn-card-skel" ] [], Html.div [ class "ws-skel is-short" ] [] ]

                Failed words ->
                    [ Html.div [ class "ws-empty ws-list-empty", id "ws-truth-failed" ] [ Html.p [] [ Html.text words ] ] ]

                Got story ->
                    storyView ctx model story
            )
        ]
    ]


chip : String -> String -> Html msg
chip tone words =
    Html.span [ class ("ws-kn-chip " ++ tone) ] [ Html.text words ]


stateChip : Truth -> Html msg
stateChip t =
    case t.state of
        "active" ->
            chip "is-live" "LIVE"

        "disputed" ->
            chip "is-disputed" "DISPUTED"

        "replaced" ->
            chip "is-ended" "REPLACED"

        "retired" ->
            chip "is-ended" "RETIRED"

        other ->
            chip "is-ended" (String.toUpper other)


storyView : Context -> Model -> T.Story -> List (Html Msg)
storyView ctx model story =
    let
        t =
            story.truth

        may =
            T.mayOf t

        busy =
            model.acting == Just t.id

        asking =
            model.ask
                |> Maybe.andThen
                    (\a ->
                        if a.at == "page" && a.truthId == t.id then
                            Just a

                        else
                            Nothing
                    )

        refusal =
            case model.refused of
                Just ( which, words ) ->
                    if which == t.id then
                        words

                    else
                        ""

                Nothing ->
                    ""

        actButton key label icon primary what =
            Html.button
                [ A.type_ "button"
                , class "ws-agent-btn"
                , classList [ ( "is-primary", primary ), ( "is-busy", busy ) ]
                , id ("ws-truth-" ++ key)
                , A.attribute "aria-disabled"
                    (if busy then
                        "true"

                     else
                        "false"
                    )
                , A.attribute "aria-describedby" "ws-truth-refused"
                , E.onClick what
                ]
                (case icon of
                    Just i ->
                        [ Icon.icon i Icon.S16, Html.text label ]

                    Nothing ->
                        [ Html.text label ]
                )

        actions =
            List.filterMap identity
                [ if may.confirm then
                    Just (actButton "confirm" "Confirm" (Just "check") True (Act t.id "confirm"))

                  else
                    Nothing
                , if may.dispute then
                    Just
                        (Html.button
                            [ A.type_ "button"
                            , class "ws-agent-btn"
                            , id (T.wrongId "page" t.id)
                            , A.attribute "aria-expanded"
                                (if asking /= Nothing then
                                    "true"

                                 else
                                    "false"
                                )
                            , E.onClick (Wrong "page" t.id)
                            ]
                            [ Html.text "Wrong?" ]
                        )

                  else
                    Nothing
                , if may.unpin then
                    Just (actButton "unpin" "Unpin" (Just "pin-slash") False (Act t.id "unpin"))

                  else if may.pin then
                    Just (actButton "pin" "Pin" (Just "pin") False (Act t.id "pin"))

                  else
                    Nothing
                , if may.retire then
                    Just
                        (Html.button
                            [ A.type_ "button"
                            , class "ws-agent-btn"
                            , id "ws-truth-retire"
                            , A.attribute "aria-expanded"
                                (if model.retiring /= Nothing then
                                    "true"

                                 else
                                    "false"
                                )
                            , E.onClick StartRetire
                            ]
                            [ Html.text "Retire" ]
                        )

                  else
                    Nothing
                ]

        when ms =
            R.relative ctx.zone ctx.now ms

        provenance =
            List.filterMap identity
                [ t.threadId
                    |> Maybe.map
                        (\tid ->
                            ( "From"
                            , [ Html.a [ class "ws-link", A.href (Route.toPath ctx.config.pageBase (Route.Thread tid)) ]
                                    [ Html.text (ctx.threadTitle tid |> Maybe.map T.clean |> Maybe.withDefault ("Thread " ++ String.fromInt tid)) ]
                              ]
                            )
                        )
                , Just ( "Written by", [ Html.text (T.authorWords t.author) ] )
                , t.askedBy |> Maybe.map (\name -> ( "Asked in a message by", [ Html.text (T.clean name) ] ))
                , Just
                    ( "Born"
                    , Html.span [ A.attribute "data-tip" (R.exact ctx.zone t.createdAt) ] [ Html.text (when t.createdAt) ]
                        :: (case t.replaces of
                                Just old ->
                                    [ Html.text " · replaces ", Html.a [ class "ws-link", A.href (href ctx old) ] [ Html.text ("#" ++ String.fromInt old) ] ]

                                Nothing ->
                                    []
                           )
                    )
                , Just
                    ( "Confirmed"
                    , case t.confirmedBy of
                        Just by ->
                            [ Html.text
                                (T.clean by.name
                                    ++ (if by.role == "" then
                                            ""

                                        else
                                            " (" ++ by.role ++ ")"
                                       )
                                    ++ (case t.confirmedAt of
                                            Just at ->
                                                ", " ++ when at

                                            Nothing ->
                                                ""
                                       )
                                )
                            ]

                        Nothing ->
                            [ Html.text "Not yet" ]
                    )
                , if T.byBuilder t then
                    Just
                        ( "Review"
                        , [ Html.text
                                (if t.reviewed then
                                    "Reviewed by an owner"

                                 else
                                    "Unreviewed: read apart until an owner confirms it"
                                )
                          ]
                        )

                  else
                    Nothing
                , t.endedAt
                    |> Maybe.map
                        (\at ->
                            ( "Ended"
                            , Html.text (when at)
                                :: (case ( t.replacedBy, t.retiredReason ) of
                                        ( Just next, _ ) ->
                                            [ Html.text " · replaced by ", Html.a [ class "ws-link", A.href (href ctx next) ] [ Html.text ("#" ++ String.fromInt next) ] ]

                                        ( Nothing, Just reason ) ->
                                            [ Html.text (" · " ++ T.clean reason) ]

                                        _ ->
                                            []
                                   )
                            )
                        )
                ]

        disputes =
            List.filter (\d -> not (List.member d.state [ "flagged", "dismissed", "promoted" ])) story.disputes

        section key heading content =
            Html.section [ class "ws-kn-section", id ("ws-truth-" ++ key), A.attribute "aria-labelledby" ("ws-truth-" ++ key ++ "-h") ]
                (Html.h3 [ class "ws-kn-eyebrow", id ("ws-truth-" ++ key ++ "-h") ] [ Html.text heading ] :: content)

        pointer label l =
            Html.li [ class "ws-kn-pointer" ]
                [ Html.span [ class "ws-kn-pointer-label" ] [ Html.text label ]
                , Html.a [ class "ws-link", classList [ ( "is-struck", l.state /= Just "active" ) ], A.href (href ctx l.id) ]
                    [ Html.text (Maybe.map T.clean l.line |> Maybe.withDefault ("#" ++ String.fromInt l.id)) ]
                , case l.note of
                    Just note ->
                        Html.span [ class "ws-kn-pointer-note" ] [ Html.text (" · " ++ T.clean note) ]

                    Nothing ->
                        Html.text ""
                ]
    in
    [ Html.article [ class "ws-card ws-kn-card", classList [ ( "is-struck", not (T.isLive t) ) ], id "ws-truth-card", A.tabindex -1 ]
        [ Html.div [ class "ws-card-top" ]
            [ Html.span [ class "ws-kn-card-state" ]
                [ stateChip t
                , if T.byBuilder t && not t.reviewed then
                    chip "is-unreviewed" "UNREVIEWED"

                  else
                    Html.text ""
                , if t.pinned then
                    Html.span [ class "ws-kn-pinned-word" ] [ Icon.icon "pin" Icon.S12, Html.text "Pinned" ]

                  else
                    Html.text ""
                ]
            , Html.span [ class "ws-time" ] [ Html.text ("#" ++ String.fromInt t.id) ]
            ]
        , Html.h3 [ class "ws-card-title ws-kn-title" ] [ Html.text (T.clean t.line) ]
        , Html.p [ class "ws-kn-use" ] [ Html.strong [] [ Html.text "Use when " ], Html.text (T.clean t.useWhen) ]
        , case t.body of
            Just body ->
                Html.p [ class "ws-card-body ws-kn-body" ] (Text.view (T.clean body))

            Nothing ->
                Html.text ""
        , if t.tags == [] then
            Html.text ""

          else
            Html.p [ class "ws-kn-facts" ] (List.map (\tag -> Html.span [ class "ws-tag-chip" ] [ Html.text (T.clean tag) ]) t.tags)
        , if actions == [] then
            Html.text ""

          else
            Html.div [ class "ws-agent-actions ws-kn-actions" ] actions
        , Html.p [ class "ws-kn-refused", id "ws-truth-refused", A.attribute "role" "status" ] [ Html.text refusal ]
        , case asking of
            Just a ->
                T.askView askConfig a

            Nothing ->
                Html.text ""
        , case model.retiring of
            Just r ->
                T.reasonForm
                    { key = "retire"
                    , label = "Why does it end?"
                    , placeholder = "A short reason"
                    , limit = 200
                    , value = r.reason
                    , busy = r.busy
                    , error = r.error
                    , send = "Retire"
                    , note = Nothing
                    , onInput = RetireReason
                    , onSend = RetireSend
                    , onCancel = RetireCancel
                    }

            Nothing ->
                Html.text ""
        , Html.dl [ class "ws-kn-provenance" ]
            (List.concatMap (\( label, content ) -> [ Html.dt [] [ Html.text label ], Html.dd [] content ]) provenance)
        ]
    , if t.flags == [] then
        Html.text ""

      else
        section "flags"
            "FLAGS"
            [ Html.ul [ class "ws-kn-list" ]
                (List.map
                    (\f ->
                        Html.li [ class "ws-kn-flag" ]
                            [ Html.span [ class "ws-kn-flag-who" ] [ Html.text (T.clean f.by) ]
                            , Html.span [ class "ws-kn-flag-when" ] [ Html.text (" · " ++ when f.at) ]
                            , Html.p [ class "ws-kn-flag-reason" ] [ Html.text (T.clean f.reason) ]
                            ]
                    )
                    t.flags
                )
            , if may.dismiss then
                Html.div [ class "ws-agent-actions" ]
                    [ Html.button
                        [ A.type_ "button"
                        , class "ws-agent-btn"
                        , id "ws-truth-dismiss"
                        , A.attribute "aria-disabled"
                            (if busy then
                                "true"

                             else
                                "false"
                            )
                        , A.attribute "aria-describedby" "ws-truth-refused"
                        , E.onClick (Act t.id "dismiss")
                        ]
                        [ Html.text "Dismiss the flags" ]
                    ]

              else
                Html.text ""
            ]
    , if disputes == [] then
        Html.text ""

      else
        section "disputes"
            "DISPUTES"
            [ Html.ul [ class "ws-kn-list" ]
                (List.map
                    (\d ->
                        Html.li [ class "ws-kn-flag" ]
                            [ Html.span [ class "ws-kn-flag-who" ] [ Html.text ("Disputed by " ++ T.clean d.openedName) ]
                            , Html.span [ class "ws-kn-flag-when" ]
                                [ Html.text
                                    (" · "
                                        ++ when d.at
                                        ++ (case d.outcome of
                                                Just o ->
                                                    " · " ++ o

                                                Nothing ->
                                                    " · open"
                                           )
                                    )
                                ]
                            , case d.reason of
                                Just reason ->
                                    Html.p [ class "ws-kn-flag-reason" ] [ Html.text (T.clean reason) ]

                                Nothing ->
                                    Html.text ""
                            , case d.threadId of
                                Just tid ->
                                    Html.a [ class "ws-link", A.href (Route.toPath ctx.config.pageBase (Route.Thread tid)) ] [ Html.text "The correction thread" ]

                                Nothing ->
                                    Html.text ""
                            ]
                    )
                    disputes
                )
            ]
    , if story.history == [] then
        Html.text ""

      else
        section "history"
            "HISTORY"
            [ Html.ol [ class "ws-kn-history" ]
                (Html.li [ class "ws-kn-step is-now" ]
                    [ Html.span [ class "ws-kn-step-line" ] [ Html.text (T.clean t.line) ]
                    , Html.span [ class "ws-kn-step-meta" ] [ Html.text ("#" ++ String.fromInt t.id ++ " · since " ++ when t.createdAt) ]
                    ]
                    :: List.map
                        (\h ->
                            Html.li [ class "ws-kn-step" ]
                                [ Html.a [ class "ws-kn-step-line is-struck", A.href (href ctx h.id) ] [ Html.text (T.clean h.line) ]
                                , Html.span [ class "ws-kn-step-meta" ]
                                    [ Html.text
                                        ("#"
                                            ++ String.fromInt h.id
                                            ++ (h.endedAt |> Maybe.map (\e -> " · ended " ++ when e) |> Maybe.withDefault "")
                                        )
                                    ]
                                , case h.retiredReason of
                                    Just reason ->
                                        Html.span [ class "ws-kn-step-meta" ] [ Html.text (T.clean reason) ]

                                    Nothing ->
                                        Html.text ""
                                ]
                        )
                        story.history
                    ++ (if story.historyMore then
                            [ Html.li [ class "ws-kn-step" ] [ Html.span [ class "ws-kn-step-meta" ] [ Html.text "And older ones." ] ] ]

                        else
                            []
                       )
                )
            ]
    , if story.linksOut == [] && story.linksIn == [] then
        Html.text ""

      else
        section "see-also"
            "SEE ALSO"
            [ Html.ul [ class "ws-kn-list" ]
                (List.map (pointer "Points to:") story.linksOut ++ List.map (pointer "Pointed to from:") story.linksIn)
            ]
    , if story.alongside == [] then
        Html.text ""

      else
        section "alongside"
            "OFTEN USED ALONGSIDE"
            [ Html.ul [ class "ws-kn-list" ]
                (List.map
                    (\a ->
                        Html.li [ class "ws-kn-pointer" ]
                            [ Html.a [ class "ws-link", classList [ ( "is-struck", a.state /= "active" ) ], A.href (href ctx a.id) ] [ Html.text (T.clean a.line) ]
                            , Html.span [ class "ws-kn-pointer-note" ] [ Html.text (" · " ++ String.fromInt a.count ++ " times") ]
                            ]
                    )
                    story.alongside
                )
            ]
    , if story.citedIn == [] then
        Html.text ""

      else
        section "cited"
            "CITED IN"
            [ Html.div [ class "ws-rel-threads" ]
                (List.map
                    (\c ->
                        Html.a [ class "ws-rel-thread", A.href (Route.toPath ctx.config.pageBase (Route.Thread c.threadId)) ]
                            [ Icon.icon "chat-bubble-left-right" Icon.S16, Html.span [ class "ws-rel-thread-title" ] [ Html.text (T.clean c.title) ] ]
                    )
                    story.citedIn
                )
            ]
    ]
