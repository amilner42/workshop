module Workshop.Route exposing (Route(..), fromPath, fromUrl, toPath)

{-| Where in the Workshop: the Inbox (`<base>`), one thread
(`<base>/t/:id`), the releases (`<base>/releases`), the reader's own
agent's panel (`<base>/agent`), the knowledge base (`<base>/knowledge`),
one truth (`<base>/knowledge/:id`), the library's skills (`<base>/skills`)
or one skill (`<base>/skills/:name`, `workshop-` and lowercase letters,
digits and hyphens). The base is the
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
    | Knowledge
    | Truth Int
    | Skills
    | Skill String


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

        Just [ "knowledge" ] ->
            Just Knowledge

        Just [ "knowledge", id ] ->
            String.toInt id |> Maybe.andThen positive |> Maybe.map Truth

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

        Knowledge ->
            root ++ "/knowledge"

        Truth id ->
            root ++ "/knowledge/" ++ String.fromInt id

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
