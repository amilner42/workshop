module Workshop.Route exposing (DocsAt(..), Route(..), docSlug, fromPath, fromUrl, toPath)

{-| Where in the Workshop: the Inbox (`<base>`), one thread
(`<base>/t/:id`), the releases (`<base>/releases`), the reader's own
agent's panel (`<base>/agent`), the docs (`<base>/docs`; `DocsAt` names
where in them), the library's skills (`<base>/skills`) or one skill
(`<base>/skills/:name`, `workshop-` and lowercase letters, digits and
hyphens). An address of the knowledge base before docs
(`<base>/knowledge...`) is `OldKnowledge`: the page shows the docs and
puts their address in its place. The base is the
host's (`Config.pageBase`, `/workshop` by default). Any other address
under the base is no Workshop address (`Nothing`): the host's unknown page.
-}

import Url exposing (Url)


type Route
    = Inbox
    | Thread Int
    | Releases
    | Release String
    | MyAgent
    | Docs DocsAt
    | OldKnowledge
    | Skills
    | Skill String


{-| Where in the docs: the list (`/docs`), the tags (`/docs/tags`), a new
doc's editor (`/docs/new`), a doc (`/docs/<slug>`), one of its versions
(`/docs/<slug>/v/<n>`), its history (`/docs/<slug>/history`) or its editor
(`/docs/<slug>/edit`). A slug is lowercase letters, digits and hyphens,
60 at most; `tags` and `new` are never a doc's.
-}
type DocsAt
    = DocList
    | DocTags
    | DocNew
    | DocPage String
    | DocVersion String Int
    | DocHistory String
    | DocEdit String
    | QueryList
    | QueryNew
    | QueryPage String
    | QueryEdit String
    | QueryHistory String


{-| The doc an address is about, if any.
-}
docSlug : DocsAt -> Maybe String
docSlug at =
    case at of
        DocPage s ->
            Just s

        DocVersion s _ ->
            Just s

        DocHistory s ->
            Just s

        DocEdit s ->
            Just s

        _ ->
            Nothing


{-| The Workshop address a URL names, if any. The query and the fragment
are not read.
-}
fromUrl : String -> Url -> Maybe Route
fromUrl base url =
    case fromPath base url.path of
        Just Releases ->
            -- One release picked: `<base>/releases?v=<version>` (the same
            -- page address, so a host serves nothing new).
            case url.query |> Maybe.andThen versionOf of
                Just v ->
                    Just (Release v)

                Nothing ->
                    Just Releases

        other ->
            other


versionOf : String -> Maybe String
versionOf query =
    query
        |> String.split "&"
        |> List.filterMap
            (\pair ->
                case String.split "=" pair of
                    [ "v", v ] ->
                        if String.startsWith "v" v && String.length v <= 12 && String.length v > 1 && String.all Char.isDigit (String.dropLeft 1 v) then
                            Just v

                        else
                            Nothing

                    _ ->
                        Nothing
            )
        |> List.head


fromPath : String -> String -> Maybe Route
fromPath base path =
    let
        root =
            trimSlashes base

        segments s =
            String.split "/" (trimSlashes s) |> List.filter ((/=) "")

        under =
            segments path
    in
    case dropPrefix (segments root) under of
        Just [] ->
            Just Inbox

        Just [ "releases" ] ->
            Just Releases

        Just [ "agent" ] ->
            Just MyAgent

        Just ("knowledge" :: _) ->
            Just OldKnowledge

        Just ("docs" :: rest) ->
            docsAt rest |> Maybe.map Docs

        Just [ "skills" ] ->
            Just Skills

        Just [ "skills", name ] ->
            if skillName name then
                Just (Skill name)

            else
                Nothing

        Just [ "t", id ] ->
            String.toInt id |> Maybe.map Thread

        _ ->
            Nothing


docsAt : List String -> Maybe DocsAt
docsAt rest =
    case rest of
        [] ->
            Just DocList

        [ "tags" ] ->
            Just DocTags

        [ "new" ] ->
            Just DocNew

        [ "queries" ] ->
            Just QueryList

        [ "queries", "new" ] ->
            Just QueryNew

        [ "queries", name ] ->
            ifQuery name QueryPage

        [ "queries", name, "edit" ] ->
            ifQuery name QueryEdit

        [ "queries", name, "history" ] ->
            ifQuery name QueryHistory

        [ slug ] ->
            ifSlug slug DocPage

        [ slug, "history" ] ->
            ifSlug slug DocHistory

        [ slug, "edit" ] ->
            ifSlug slug DocEdit

        [ slug, "v", n ] ->
            String.toInt n
                |> Maybe.andThen positive
                |> Maybe.andThen (\v -> ifSlug slug (\s -> DocVersion s v))

        _ ->
            Nothing


{-| A saved query's name: a lowercase letter, then lowercase letters,
digits and hyphens, 40 at most (`new` is never one).
-}
ifQuery : String -> (String -> DocsAt) -> Maybe DocsAt
ifQuery name make =
    case String.uncons name of
        Just ( first, _ ) ->
            if
                String.length name
                    <= 40
                    && Char.isLower first
                    && String.all (\c -> Char.isLower c || Char.isDigit c || c == '-') name
                    && name
                    /= "new"
            then
                Just (make name)

            else
                Nothing

        Nothing ->
            Nothing


ifSlug : String -> (String -> DocsAt) -> Maybe DocsAt
ifSlug slug make =
    case String.uncons slug of
        Just ( first, _ ) ->
            if
                String.length slug
                    <= 60
                    && first
                    /= '-'
                    && String.all (\c -> (Char.isLower c && Char.isAlpha c) || Char.isDigit c || c == '-') slug
                    && not (List.member slug [ "tags", "new", "queries" ])
            then
                Just (make slug)

            else
                Nothing

        Nothing ->
            Nothing


skillName : String -> Bool
skillName name =
    String.startsWith "workshop-" name
        && String.length name
        <= 80
        && String.all (\c -> Char.isLower c || Char.isDigit c || c == '-') name


dropPrefix : List String -> List String -> Maybe (List String)
dropPrefix prefix list =
    case ( prefix, list ) of
        ( [], rest ) ->
            Just rest

        ( p :: ps, x :: xs ) ->
            if p == x then
                dropPrefix ps xs

            else
                Nothing

        ( _ :: _, [] ) ->
            Nothing


trimSlashes : String -> String
trimSlashes s =
    if String.endsWith "/" s && String.length s > 1 then
        trimSlashes (String.dropRight 1 s)

    else
        s


{-| The address of a Workshop place under the base.
-}
toPath : String -> Route -> String
toPath base route =
    let
        root =
            if base == "/" then
                ""

            else
                trimSlashes base
    in
    case route of
        Inbox ->
            if root == "" then
                "/"

            else
                root

        Thread id ->
            root ++ "/t/" ++ String.fromInt id

        Releases ->
            root ++ "/releases"

        Release v ->
            root ++ "/releases?v=" ++ v

        MyAgent ->
            root ++ "/agent"

        Docs at ->
            root
                ++ "/docs"
                ++ (case at of
                        DocList ->
                            ""

                        DocTags ->
                            "/tags"

                        DocNew ->
                            "/new"

                        DocPage s ->
                            "/" ++ s

                        DocVersion s n ->
                            "/" ++ s ++ "/v/" ++ String.fromInt n

                        DocHistory s ->
                            "/" ++ s ++ "/history"

                        DocEdit s ->
                            "/" ++ s ++ "/edit"

                        QueryList ->
                            "/queries"

                        QueryNew ->
                            "/queries/new"

                        QueryPage n ->
                            "/queries/" ++ n

                        QueryEdit n ->
                            "/queries/" ++ n ++ "/edit"

                        QueryHistory n ->
                            "/queries/" ++ n ++ "/history"
                   )

        OldKnowledge ->
            root ++ "/docs"

        Skills ->
            root ++ "/skills"

        Skill name ->
            root ++ "/skills/" ++ name


positive : Int -> Maybe Int
positive n =
    if n > 0 then
        Just n

    else
        Nothing
