module Workshop.SkillsPane exposing (Model, Msg(..), Skill, Summary, columnView, detailView, init, show, title, update)

{-| The library's skills, read only (`<pageBase>/skills` and
`<pageBase>/skills/<name>`; docs/client.md, "Skills"): the list, each row
its name and what it is for, filtered by a search on this page; and one
skill's page: its name, what it is for, its text (`Workshop.Markdown`:
drawn as text, never as HTML), its reference files, and its sources and
licences, folded. What the agents load is the host's copy; this shows the
library's text at the host's version, and says so.
-}

import Html exposing (Html)
import Html.Attributes as A exposing (class, classList, id)
import Html.Events as E
import Json.Decode as D
import Workshop.Config exposing (Config)
import Workshop.Http as Api
import Workshop.Icon as Icon
import Workshop.Markdown as Markdown
import Workshop.Route as Route


type alias Summary =
    { name : String, description : String }


type alias Skill =
    { name : String
    , description : String
    , body : String
    , references : List { file : String, text : String }
    , sources : List { file : String, text : String }
    }


type Load a
    = Waiting
    | Got a
    | Failed String


type alias Model =
    { list : Load ( String, List Summary )
    , query : String
    , shown : Maybe String
    , skill : Load ( String, Skill )
    , sourcesOpen : Bool
    }


type Msg
    = GotList (Result Api.Error ( String, List Summary ))
    | GotSkill String (Result Api.Error ( String, Skill ))
    | Typed String
    | ToggleSources


{-| The pane, on the list (`Nothing`) or one skill's page.
-}
init : Config -> Maybe String -> ( Model, Cmd Msg )
init config shown =
    let
        ( model, cmd ) =
            show config shown { list = Waiting, query = "", shown = Nothing, skill = Waiting, sourcesOpen = False }
    in
    ( model, Cmd.batch [ Api.get config (config.apiBase ++ "/skills") listDecoder GotList, cmd ] )


{-| Another skills address while the pane is up: the list stays.
-}
show : Config -> Maybe String -> Model -> ( Model, Cmd Msg )
show config shown model =
    if shown == model.shown then
        ( model, Cmd.none )

    else
        case shown of
            Just name ->
                ( { model | shown = shown, skill = Waiting, sourcesOpen = False }
                , Api.get config (config.apiBase ++ "/skills/" ++ name) skillDecoder (GotSkill name)
                )

            Nothing ->
                ( { model | shown = Nothing }, Cmd.none )


title : Model -> String
title model =
    Maybe.withDefault "Skills" model.shown


update : Msg -> Model -> Model
update msg model =
    case msg of
        GotList (Ok l) ->
            { model | list = Got l }

        GotList (Err e) ->
            { model | list = Failed (Api.errorMessage e) }

        GotSkill name result ->
            if model.shown /= Just name then
                model

            else
                case result of
                    Ok s ->
                        { model | skill = Got s }

                    Err e ->
                        { model
                            | skill =
                                Failed
                                    (if Api.errorCode e == "not_found" then
                                        "No skill with that name."

                                     else
                                        Api.errorMessage e
                                    )
                        }

        Typed words ->
            { model | query = words }

        ToggleSources ->
            { model | sourcesOpen = not model.sourcesOpen }


listDecoder : D.Decoder ( String, List Summary )
listDecoder =
    D.map2 Tuple.pair
        (D.field "version" D.string)
        (D.field "skills" (D.list (D.map2 Summary (D.field "name" D.string) (D.field "description" D.string))))


skillDecoder : D.Decoder ( String, Skill )
skillDecoder =
    let
        file =
            D.map2 (\f t -> { file = f, text = t }) (D.field "file" D.string) (D.field "text" D.string)
    in
    D.map2 Tuple.pair
        (D.field "version" D.string)
        (D.field "skill"
            (D.map5 Skill
                (D.field "name" D.string)
                (D.field "description" D.string)
                (D.field "body" D.string)
                (D.field "references" (D.list file))
                (D.field "sources" (D.list file))
            )
        )


{-| Whether a skill answers a search: every word in its name or what it is for.
-}
matches : String -> Summary -> Bool
matches query s =
    let
        hay =
            String.toLower (s.name ++ " " ++ s.description)
    in
    String.words (String.toLower query) |> List.all (\w -> String.contains w hay)


{-| The list column: the search, then a row a skill (the shown one
selected).
-}
columnView : Config -> Model -> List (Html Msg)
columnView config model =
    [ Html.div [ class "ws-col-body ws-kn-log", id "ws-skills" ]
        [ Html.div [ class "ws-kn" ] (listView config model) ]
    ]


{-| The detail: the skill picked, read like a document, or what skills are.
-}
detailView : Config -> Model -> List (Html Msg)
detailView config model =
    case model.shown of
        Nothing ->
            [ Html.div [ class "ws-pane-empty", id "ws-sk-pick" ]
                [ Html.div [ class "ws-empty-words" ]
                    [ Html.p [ class "ws-empty-title" ] [ Html.text "Pick a skill to read it" ]
                    , Html.p [] [ Html.text "Skills are the procedures and know-how the agents load when a task calls for them, as the library writes them." ]
                    ]
                ]
            ]

        Just name ->
            [ Html.header [ class "ws-head ws-detail-head" ]
                [ Html.a
                    [ class "ws-icon-btn ws-back ws-kn-back"
                    , id "ws-sk-back"
                    , A.href (Route.toPath config.pageBase Route.Skills)
                    , A.attribute "aria-label" "Skills"
                    , A.attribute "data-tip" "Skills"
                    ]
                    [ Icon.icon "chevron-left" Icon.S20 ]
                , Html.div [ class "ws-head-main" ]
                    [ Html.h2 [ class "ws-head-title ws-rel-title" ] [ Html.text name ]
                    , Html.div [ class "ws-head-status" ] [ Html.span [ class "ws-head-quiet" ] [ Html.text "Skill" ] ]
                    ]
                ]
            , Html.div [ class "ws-log ws-detail-log", id "ws-sk-page" ] (pageView model)
            ]


listView : Config -> Model -> List (Html Msg)
listView config model =
    [ Html.div [ class "ws-kn-search", A.attribute "role" "search" ]
        [ Html.label [ class "ws-sr-only", A.for "ws-sk-q" ] [ Html.text "Search skills" ]
        , Icon.icon "magnifying-glass" Icon.S16
        , Html.input
            [ id "ws-sk-q"
            , class "ws-kn-input"
            , A.type_ "search"
            , A.placeholder "Search skills"
            , A.value model.query
            , A.maxlength 200
            , E.onInput Typed
            ]
            []
        ]
    , case model.list of
        Waiting ->
            Html.div [ class "ws-sk-rows" ] (List.repeat 4 (Html.div [ class "ws-skel ws-kn-skel" ] []))

        Failed e ->
            Html.p [ class "ws-kn-refused", id "ws-sk-error" ] [ Html.text e ]

        Got ( version, skills ) ->
            let
                shown =
                    List.filter (matches model.query) skills
            in
            Html.div [ class "ws-sk-rows" ]
                (Html.p [ class "ws-kn-note", id "ws-sk-note" ]
                    [ Html.text ("From the library, version " ++ version ++ ". The agents load this app's own copies.") ]
                    :: (if shown == [] then
                            [ Html.p [ class "ws-sk-none", id "ws-sk-none" ] [ Html.text "No skill matches." ] ]

                        else
                            List.map (row config model.shown) shown
                       )
                )
    ]


row : Config -> Maybe String -> Summary -> Html Msg
row config shown s =
    Html.a [ class "ws-sk-row", classList [ ( "is-selected", shown == Just s.name ) ], id ("ws-sk-row-" ++ s.name), A.href (Route.toPath config.pageBase (Route.Skill s.name)) ]
        [ Html.span [ class "ws-sk-name" ] [ Html.text s.name ]
        , Html.span [ class "ws-sk-desc" ] [ Html.text s.description ]
        ]


pageView : Model -> List (Html Msg)
pageView model =
    case model.skill of
        Waiting ->
            [ Html.div [ class "ws-detail" ] [ Html.div [ class "ws-skel ws-kn-skel" ] [], Html.div [ class "ws-skel ws-kn-skel" ] [] ] ]

        Failed e ->
            [ Html.div [ class "ws-detail" ] [ Html.p [ class "ws-kn-refused", id "ws-sk-error" ] [ Html.text e ] ] ]

        Got ( version, s ) ->
            [ Html.article [ class "ws-detail ws-doc ws-sk-card", id "ws-sk-card" ]
                -- One title: the head's. Under it, what the skill is for, as a
                -- quiet lead line, then where the text comes from.
                ([ Html.header [ class "ws-doc-head" ]
                    [ Html.p [ class "ws-doc-lead ws-sk-use" ] [ Html.text s.description ]
                    , Html.p [ class "ws-doc-meta ws-sk-version", id "ws-sk-version" ]
                        [ Html.text ("The library's text, version " ++ version ++ ". The agents load this app's own copy; this app's own instructions win where they differ.") ]
                    ]
                 , Html.div [ class "ws-md", id "ws-sk-body" ] (Markdown.view s.body)
                 ]
                    ++ List.map
                        (\r ->
                            Html.section [ class "ws-sk-ref" ]
                                [ Html.p [ class "ws-doc-meta ws-sk-file" ] [ Html.text r.file ]
                                , Html.div [ class "ws-md" ] (Markdown.view r.text)
                                ]
                        )
                        s.references
                    ++ [ Html.section [ class "ws-sk-sources" ]
                            [ Html.button
                                [ A.type_ "button"
                                , class "ws-disclose ws-sk-sources-toggle"
                                , id "ws-sk-sources-toggle"
                                , A.attribute "aria-expanded"
                                    (if model.sourcesOpen then
                                        "true"

                                     else
                                        "false"
                                    )
                                , A.attribute "aria-controls" "ws-sk-sources"
                                , E.onClick ToggleSources
                                ]
                                [ Icon.icon "chevron-down" Icon.S16, Html.text "Sources and licences" ]
                            , if model.sourcesOpen then
                                Html.div [ class "ws-sk-sources-body", id "ws-sk-sources" ]
                                    (List.concatMap
                                        (\f ->
                                            [ Html.p [ class "ws-doc-meta ws-sk-file" ] [ Html.text f.file ]
                                            , Html.div [ class "ws-md" ] (Markdown.view f.text)
                                            ]
                                        )
                                        s.sources
                                    )

                              else
                                Html.text ""
                            ]
                       ]
                )
            ]
