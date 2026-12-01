module Main exposing (main)

{-| A minimal host: how an Elm `Browser.application` embeds the Workshop.
It typechecks the library here, and doubles as the embedding example
(docs/client.md).

The host owns the URL, the navigation key, its bar and its menu, and who
is reading. It shows the Workshop only to a role-holder (its flags'
`workshop`, from its own "who am I"): anyone else at a Workshop address
gets the host's own unknown page, as does any 404 the Workshop's doors
answer (`Page.NotFound`).

Flags: `{csrf: String, workshop: {role, unread} | null}`.

-}

import Browser
import Browser.Navigation as Nav
import Html exposing (Html)
import Html.Attributes exposing (class, href)
import Json.Decode as D
import Url exposing (Url)
import Workshop.Bell as Bell
import Workshop.Camera as Camera
import Workshop.Config as Config exposing (Config)
import Workshop.Menu as Menu
import Workshop.Page as Page
import Workshop.Route as Route


type Page
    = Home
    | Unknown
    | Workshop Page.Model


type alias Model =
    { key : Nav.Key
    , config : Config
    , membership : Maybe Menu.Membership
    , page : Page
    , camera : Camera.State
    , bell : Maybe Bell.Model -- a role-holder's

    -- the camera's screenshot, carried to the Workshop's Inbox, once
    , shot : Maybe Camera.Shot
    }


type Msg
    = UrlRequested Browser.UrlRequest
    | UrlChanged Url
    | WorkshopMsg Page.Msg
    | CameraMsg Camera.Msg
    | BellMsg Bell.Msg


main : Program D.Value Model Msg
main =
    Browser.application
        { init = init
        , update = update
        , view = view
        , subscriptions = subscriptions
        , onUrlRequest = UrlRequested
        , onUrlChange = UrlChanged
        }


init : D.Value -> Url -> Nav.Key -> ( Model, Cmd Msg )
init flags url key =
    let
        csrf =
            D.decodeValue (D.field "csrf" D.string) flags |> Result.withDefault ""

        membership =
            D.decodeValue (D.field "workshop" (D.nullable Menu.decoder)) flags |> Result.withDefault Nothing

        d =
            Config.defaults

        model =
            { key = key
            , config = { d | csrf = csrf, csrfRefresh = Just "/papi/me" }
            , membership = membership
            , page = Home
            , camera = Camera.init
            , bell = Nothing
            , shot = Nothing
            }

        -- The bell, a role-holder's alone: started with the count the
        -- host's "who am I" gave.
        ( bell, bellCmd ) =
            case membership of
                Just m ->
                    Bell.init model.config m.unread |> Tuple.mapFirst Just

                Nothing ->
                    ( Nothing, Cmd.none )

        ( routed, routeCmd ) =
            route url { model | bell = bell }
    in
    ( routed, Cmd.batch [ routeCmd, Cmd.map BellMsg bellCmd ] )


{-| A new address: the Workshop keeps its page between its own addresses
(`Page.open`), starts it on the first (`Page.init`), and is left with
`Page.leave` (its socket goes).
-}
route : Url -> Model -> ( Model, Cmd Msg )
route url model =
    case Route.fromUrl model.config.pageBase url of
        Just at ->
            if model.membership == Nothing then
                leaving model ( { model | page = Unknown }, Cmd.none )

            else
                let
                    ( pageModel, cmd ) =
                        case model.page of
                            Workshop current ->
                                Page.open at current

                            _ ->
                                Page.init model.config at

                    ( composed, more ) =
                        case ( model.shot, at ) of
                            ( Just shot, Route.Inbox ) ->
                                Page.compose shot pageModel

                            _ ->
                                ( pageModel, Cmd.none )
                in
                ( { model | page = Workshop composed, shot = Nothing }
                , Cmd.map WorkshopMsg (Cmd.batch [ cmd, more ])
                )

        Nothing ->
            leaving model
                ( { model
                    | page =
                        if url.path == "/" then
                            Home

                        else
                            Unknown
                  }
                , Cmd.none
                )


leaving : Model -> ( Model, Cmd Msg ) -> ( Model, Cmd Msg )
leaving before ( model, cmd ) =
    case before.page of
        Workshop _ ->
            ( model, Cmd.batch [ cmd, Cmd.map WorkshopMsg Page.leave ] )

        _ ->
            ( model, cmd )


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case ( msg, model.page ) of
        ( UrlRequested (Browser.Internal url), _ ) ->
            ( model, Nav.pushUrl model.key (Url.toString url) )

        ( UrlRequested (Browser.External url), _ ) ->
            ( model, Nav.load url )

        ( UrlChanged url, _ ) ->
            -- any move closes the bell's panel (an entry is a plain link)
            route url { model | bell = Maybe.map Bell.close model.bell }

        ( BellMsg bellMsg, _ ) ->
            case model.bell of
                Just bell ->
                    Bell.update bellMsg bell
                        |> Tuple.mapBoth (\b -> { model | bell = Just b }) (Cmd.map BellMsg)

                Nothing ->
                    ( model, Cmd.none )

        ( WorkshopMsg pageMsg, Workshop pageModel ) ->
            let
                ( next, cmd, out ) =
                    Page.update pageMsg pageModel

                withPage =
                    { model | page = Workshop next }
            in
            case out of
                Page.NoOut ->
                    ( withPage, Cmd.map WorkshopMsg cmd )

                Page.Go path ->
                    ( withPage, Cmd.batch [ Cmd.map WorkshopMsg cmd, Nav.pushUrl model.key path ] )

                Page.NotFound ->
                    ( { model | page = Unknown }, Cmd.map WorkshopMsg (Cmd.batch [ cmd, Page.leave ]) )

        ( WorkshopMsg _, _ ) ->
            ( model, Cmd.none )

        ( CameraMsg cameraMsg, _ ) ->
            if model.membership == Nothing then
                ( model, Cmd.none )

            else
                let
                    ( camera, cmd, shot ) =
                        Camera.update [] cameraMsg model.camera
                in
                case shot of
                    Just s ->
                        ( { model | camera = camera, shot = Just s }
                        , Cmd.batch [ Cmd.map CameraMsg cmd, Nav.pushUrl model.key (Route.toPath model.config.pageBase Route.Inbox) ]
                        )

                    Nothing ->
                        ( { model | camera = camera }, Cmd.map CameraMsg cmd )


subscriptions : Model -> Sub Msg
subscriptions model =
    Sub.batch
        [ case model.page of
            Workshop pageModel ->
                Sub.map WorkshopMsg (Page.subscriptions pageModel)

            _ ->
                Sub.none
        , if model.membership /= Nothing then
            Sub.map CameraMsg Camera.subscriptions

          else
            Sub.none
        , case model.bell of
            Just bell ->
                Sub.map BellMsg (Bell.subscriptions bell)

            Nothing ->
                Sub.none
        ]


view : Model -> Browser.Document Msg
view model =
    { title =
        case model.page of
            Workshop pageModel ->
                Page.title pageModel

            Home ->
                "Home"

            Unknown ->
                "Not found"
    , body =
        [ bar model
        , case model.page of
            Workshop pageModel ->
                Html.map WorkshopMsg (Page.view pageModel)

            Home ->
                Html.main_ [] [ Html.h1 [] [ Html.text "Home" ] ]

            Unknown ->
                Html.main_ [] [ Html.h1 [] [ Html.text "Nothing here." ] ]
        ]
    }


{-| The host's bar: its own menu row into the Workshop with the unread dot
(the bell's live count), the camera on every page but the Workshop's own
(a new thread is one tap there), and the bell, all for a role-holder only.
-}
bar : Model -> Html Msg
bar model =
    Html.nav [ class "host-bar" ]
        (Html.a [ href "/" ] [ Html.text "Home" ]
            :: (case model.membership of
                    Just membership ->
                        [ Html.a [ href (Route.toPath model.config.pageBase Route.Inbox) ]
                            [ Html.text "Workshop"
                            , Menu.dot { membership | unread = Maybe.map Bell.unread model.bell |> Maybe.withDefault membership.unread }
                            ]
                        , case model.page of
                            Workshop _ ->
                                Html.text ""

                            _ ->
                                Html.map CameraMsg (Camera.view model.camera)
                        , case model.bell of
                            Just bell ->
                                Html.map BellMsg (Bell.view bell)

                            Nothing ->
                                Html.text ""
                        ]

                    Nothing ->
                        []
               )
        )
