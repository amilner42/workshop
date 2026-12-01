module Workshop.Viewer exposing
    ( Config
    , Shown
    , controls
    , dialogId
    , indexOf
    , neighbour
    , tabTarget
    , view
    )

{-| The Workshop's image viewer. Every image of the open thread, in order,
a message's and a card's alike: one at a time, fitted to the screen on a
dark ground, with
the count ("3 / 8"), who posted it and when, its first words, the
original in a new tab, and arrows that stop at the ends.

Elm owns which image is open (`Workshop.Page`'s `viewer`, by image id).
The zoom and the pan, the pinch, the wheel and the swipe are the
`<workshop-zoom>` element's (`assets/js/workshop_viewer.js`): one per image
(keyed by its id), so a new image always starts fitted; a swipe comes
back as a `viewerswipe` event. Only the open image and its two neighbours
load.

-}

import Html exposing (Html)
import Html.Attributes as A exposing (class, classList, id)
import Html.Events as E
import Html.Keyed as Keyed
import Json.Decode as D
import Set exposing (Set)
import Workshop.Api exposing (Image)
import Workshop.Icon as Icon


{-| One image of the thread with its caption: who posted it and when
("Agent · 3:15 pm"), and the message's first words ("" for none).
-}
type alias Shown =
    { image : Image
    , who : String
    , words : String
    }


type alias Config msg =
    { shown : List Shown
    , at : Int
    , loaded : Set Int
    , failed : Set Int
    , close : msg
    , step : Int -> Maybe String -> msg
    , loadedMsg : Int -> msg
    , failedMsg : Int -> msg
    , tab : String -> msg
    }


{-| Where an image is in the thread's list, if it is there.
-}
indexOf : Int -> List Shown -> Maybe Int
indexOf imageId shown =
    shown
        |> List.indexedMap Tuple.pair
        |> List.filter (\( _, s ) -> s.image.id == imageId)
        |> List.head
        |> Maybe.map Tuple.first


{-| The image one step on (`1`) or back (`-1`): it stops at the ends.
-}
neighbour : Int -> Int -> List Shown -> Maybe Shown
neighbour at by shown =
    if at + by < 0 then
        Nothing

    else
        shown |> List.drop (at + by) |> List.head


{-| The viewer's controls in the page's order, the arrows only while they
lead somewhere (a disabled one takes no focus).
-}
controls : Int -> Int -> List String
controls at count =
    [ "ws-viewer-orig", "ws-viewer-x" ]
        ++ (if at > 0 then
                [ "ws-viewer-prev" ]

            else
                []
           )
        ++ (if at < count - 1 then
                [ "ws-viewer-next" ]

            else
                []
           )


{-| Tab inside the viewer: the next control (Shift: the one before),
round from the last to the first, so the focus never leaves it. From
anywhere else (the dialog itself) the first, or with Shift the last.
-}
tabTarget : List String -> String -> Bool -> String
tabTarget ids current back =
    let
        n =
            List.length ids

        here =
            ids |> List.indexedMap Tuple.pair |> List.filter (\( _, c ) -> c == current) |> List.head |> Maybe.map Tuple.first

        pick i =
            ids |> List.drop (modBy (max 1 n) i) |> List.head |> Maybe.withDefault "ws-viewer-x"
    in
    case ( here, back ) of
        ( Just i, False ) ->
            pick (i + 1)

        ( Just i, True ) ->
            pick (i - 1 + n)

        ( Nothing, False ) ->
            pick 0

        ( Nothing, True ) ->
            pick (n - 1)


{-| The dialog's id: the focus goes to it on opening, and back to it when
an arrow it held is spent at an end.
-}
dialogId : String
dialogId =
    "ws-viewer-root"


view : Config msg -> Html msg
view config =
    case List.drop config.at config.shown |> List.head of
        Nothing ->
            Html.text ""

        Just current ->
            let
                count =
                    List.length config.shown

                img =
                    current.image

                failed =
                    Set.member img.id config.failed

                loaded =
                    Set.member img.id config.loaded

                ids =
                    controls config.at count

                -- A press on the ground (the scrim, the stage around the
                -- image) closes; the image, the bar and the buttons do not.
                onGround =
                    E.on "click"
                        (D.at [ "target", "dataset", "close" ] D.string
                            |> D.map (\_ -> config.close)
                        )

                trap =
                    E.preventDefaultOn "keydown"
                        (D.map3 (\k t s -> ( k, t, s ))
                            (D.field "key" D.string)
                            (D.oneOf [ D.at [ "target", "id" ] D.string, D.succeed "" ])
                            (D.oneOf [ D.field "shiftKey" D.bool, D.succeed False ])
                            |> D.andThen
                                (\( k, t, s ) ->
                                    if k == "Tab" then
                                        D.succeed ( config.tab (tabTarget ids t s), True )

                                    else
                                        D.fail "other"
                                )
                        )

                arrow by key label icon enabled =
                    Html.button
                        [ A.type_ "button"
                        , class ("ws-viewer-nav is-" ++ key)
                        , id ("ws-viewer-" ++ key)
                        , A.disabled (not enabled)
                        , A.attribute "aria-label" label
                        , A.attribute "data-tip" label
                        , E.onClick (config.step by (Just ("ws-viewer-" ++ key)))
                        ]
                        [ Icon.icon icon Icon.S24 ]

                preload by =
                    case neighbour config.at by config.shown of
                        Just s ->
                            [ ( String.fromInt s.image.id, Html.img [ A.src s.image.url, A.alt "", A.attribute "decoding" "async" ] [] ) ]

                        Nothing ->
                            []
            in
            Html.div
                [ class "ws-viewer"
                , id dialogId
                , A.attribute "role" "dialog"
                , A.attribute "aria-modal" "true"
                , A.attribute "aria-label" "Images"
                , A.attribute "data-scheme" "dark"
                , A.attribute "data-close" "1"
                , A.tabindex -1
                , onGround
                , trap
                ]
                [ Html.div [ class "ws-viewer-bar" ]
                    [ Html.p [ class "ws-viewer-count", id "ws-viewer-count", A.attribute "aria-live" "polite" ]
                        [ Html.text (String.fromInt (config.at + 1) ++ " / " ++ String.fromInt count) ]
                    , Html.p [ class "ws-viewer-caption" ]
                        [ Html.span [ class "ws-viewer-who" ] [ Html.text current.who ]
                        , if current.words == "" then
                            Html.text ""

                          else
                            Html.span [ class "ws-viewer-words" ] [ Html.text current.words ]
                        ]
                    , Html.a
                        [ class "ws-viewer-btn"
                        , id "ws-viewer-orig"
                        , A.href img.url
                        , A.target "_blank"
                        , A.rel "noopener noreferrer"
                        , A.attribute "aria-label" "Open the original in a new tab"
                        , A.attribute "data-tip" "Open original"
                        ]
                        [ Icon.icon "arrow-top-right-on-square" Icon.S20 ]
                    , Html.button
                        [ A.type_ "button"
                        , class "ws-viewer-btn"
                        , id "ws-viewer-x"
                        , A.attribute "aria-label" "Close"
                        , A.attribute "data-tip" "Close"
                        , E.onClick config.close
                        ]
                        [ Icon.icon "x-mark" Icon.S24 ]
                    ]
                , Keyed.node "div"
                    [ class "ws-viewer-frame", A.attribute "data-close" "1" ]
                    [ ( String.fromInt img.id
                      , Html.node "workshop-zoom"
                            [ class "ws-viewer-stage"
                            , classList [ ( "is-loaded", loaded ), ( "is-failed", failed ) ]
                            , A.attribute "data-close" "1"
                            , A.attribute "data-w" (String.fromInt img.width)
                            , A.attribute "data-h" (String.fromInt img.height)
                            , E.on "viewerswipe" (D.at [ "detail" ] D.int |> D.map (\by -> config.step by Nothing))
                            ]
                            (if failed then
                                [ Html.p [ class "ws-viewer-failed" ] [ Html.text "This image didn't load." ] ]

                             else
                                [ Html.img
                                    [ class "ws-viewer-img"
                                    , A.src img.url
                                    , A.alt ""
                                    , A.attribute "draggable" "false"
                                    , E.on "load" (D.succeed (config.loadedMsg img.id))
                                    , E.on "error" (D.succeed (config.failedMsg img.id))
                                    ]
                                    []
                                , Html.span [ class "ws-viewer-spin", A.attribute "aria-hidden" "true" ] []
                                ]
                            )
                      )
                    ]
                , arrow -1 "prev" "Previous image" "chevron-left" (config.at > 0)
                , arrow 1 "next" "Next image" "chevron-right" (config.at < count - 1)
                , Keyed.node "div" [ class "ws-viewer-preload", A.attribute "aria-hidden" "true" ] (preload -1 ++ preload 1)
                ]
