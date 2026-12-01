module Workshop.Text exposing (Run(..), mentionQuery, tagged, tokens, tokensWith, view, viewWith)

{-| A Workshop message's words, drawn as text and never as markup
(docs/client.md): `backticked` spans in the mono face, and http(s)
addresses as links that open apart (`rel="noopener noreferrer"`).
Everything is tokenised here and drawn with `Html.text`, so nothing a
message says can become HTML; line breaks are kept by the style. A tag
(`@name`, as the server recorded it) is drawn as a small chip with the
person's name now.
-}

import Html exposing (Html)
import Html.Attributes exposing (attribute, class, href, rel, target)


type Run
    = Plain String
    | Code String
    | Link String
    | Tag String


{-| The runs, with each tag the server recorded (`( written, name now )`)
as a `Tag` run wherever its written words stand outside code and links.
-}
tokensWith : List ( String, String ) -> String -> List Run
tokensWith tags text =
    tokens text
        |> List.concatMap
            (\run ->
                case run of
                    Plain words ->
                        List.foldl splitTag [ Plain words ] tags

                    _ ->
                        [ run ]
            )
        |> List.filter ((/=) (Plain ""))


splitTag : ( String, String ) -> List Run -> List Run
splitTag ( written, name ) runs =
    if written == "" then
        runs

    else
        List.concatMap
            (\run ->
                case run of
                    Plain words ->
                        String.split written words
                            |> List.map Plain
                            |> List.intersperse (Tag name)

                    _ ->
                        [ run ]
            )
            runs


{-| Whom the words would tag, as the server will decide it
(`Workshop.Rules.tags/2`; the server's word is the one that counts): `@`
and the name of one of `people`, any case, the longest name first, the
`@` at the start or after a character that is not a letter, digit or `_`,
the name not running on into one. The ids, each once.
-}
tagged : List { a | id : String, name : String } -> String -> List String
tagged people text =
    let
        names =
            people
                |> List.filter (\p -> p.name /= "")
                |> List.sortBy (\p -> negate (String.length p.name))

        at i =
            let
                before =
                    String.slice (i - 1) i text
            in
            if i > 0 && endsWord before then
                Nothing

            else
                names
                    |> List.filter
                        (\p ->
                            let
                                n =
                                    String.length p.name
                            in
                            String.toLower (String.slice (i + 1) (i + 1 + n) text)
                                == String.toLower p.name
                                && not (endsWord (String.slice (i + 1 + n) (i + 2 + n) text))
                        )
                    |> List.head
                    |> Maybe.map .id
    in
    String.indexes "@" text
        |> List.filterMap at
        |> List.foldl
            (\id acc ->
                if List.member id acc then
                    acc

                else
                    acc ++ [ id ]
            )
            []


{-| A letter, digit or `_` (beyond ASCII, any character with a case).
-}
endsWord : String -> Bool
endsWord s =
    case String.uncons s of
        Just ( c, _ ) ->
            Char.isAlphaNum c || c == '_' || (Char.toCode c > 127 && Char.toUpper c /= Char.toLower c)

        Nothing ->
            False


{-| A tag being typed at the end of the words: what follows its `@` (the
`@` at the start or after a space or a line break; at most 40 characters,
on one line). The composer's picker filters by it.
-}
mentionQuery : String -> Maybe String
mentionQuery text =
    case List.reverse (String.indexes "@" text) of
        i :: _ ->
            let
                query =
                    String.dropLeft (i + 1) text

                before =
                    String.slice (i - 1) i text
            in
            if (i == 0 || before == " " || before == "\n") && not (String.contains "\n" query) && String.length query <= 40 then
                Just query

            else
                Nothing

        [] ->
            Nothing


{-| The runs, in order. A backtick with no partner is plain; an address
ends at whitespace, and trailing punctuation (`.,;:!?)`) stays outside it.
-}
tokens : String -> List Run
tokens text =
    splitCode text
        |> List.concatMap
            (\run ->
                case run of
                    Plain words ->
                        links words

                    _ ->
                        [ run ]
            )
        |> List.filter ((/=) (Plain ""))


splitCode : String -> List Run
splitCode text =
    let
        parts =
            String.split "`" text

        count =
            List.length parts
    in
    parts
        |> List.indexedMap
            (\i part ->
                if modBy 2 i == 1 && i < count - 1 then
                    Code part

                else if modBy 2 i == 1 then
                    -- An unpaired backtick: put it back.
                    Plain ("`" ++ part)

                else
                    Plain part
            )
        |> merge


merge : List Run -> List Run
merge runs =
    case runs of
        (Plain a) :: (Plain b) :: rest ->
            merge (Plain (a ++ b) :: rest)

        x :: rest ->
            x :: merge rest

        [] ->
            []


links : String -> List Run
links words =
    case nextLink words of
        Nothing ->
            [ Plain words ]

        Just ( before, url, after ) ->
            Plain before :: Link url :: links after


nextLink : String -> Maybe ( String, String, String )
nextLink words =
    let
        at =
            [ String.indexes "https://" words, String.indexes "http://" words ]
                |> List.concat
                |> List.minimum
    in
    case at of
        Nothing ->
            Nothing

        Just i ->
            let
                rest =
                    String.dropLeft i words

                raw =
                    rest |> String.words |> List.head |> Maybe.withDefault ""

                rawEnd =
                    String.indexes raw rest |> List.head |> Maybe.withDefault 0

                url =
                    trimTail raw
            in
            if String.length url <= String.length "https://" then
                Nothing

            else
                Just
                    ( String.left i words
                    , url
                    , String.dropLeft (i + rawEnd + String.length url) words
                    )


trimTail : String -> String
trimTail url =
    if List.any (\c -> String.endsWith c url) [ ".", ",", ";", ":", "!", "?", ")", "'", "\"" ] then
        trimTail (String.dropRight 1 url)

    else
        url


view : String -> List (Html msg)
view text =
    viewWith [] text


{-| The words with their tags as chips (`( written, name now )` each).
-}
viewWith : List ( String, String ) -> String -> List (Html msg)
viewWith tags text =
    tokensWith tags text
        |> List.map
            (\run ->
                case run of
                    Plain words ->
                        Html.text words

                    Code words ->
                        Html.code [ class "ws-code" ] (breakable words)

                    Link url ->
                        Html.a [ href url, target "_blank", rel "noopener noreferrer", class "ws-link" ] (breakable url)

                    Tag name ->
                        Html.span [ class "ws-tag", attribute "data-tip" ("Tagged: " ++ name) ] [ Html.text ("@" ++ name) ]
            )


{-| A path or an address, with a place to wrap after each `/`, `.`, `_`
and `-` (a `<wbr>`: nothing when copied), so a long one wraps where it
reads, never mid-word.
-}
breakable : String -> List (Html msg)
breakable words =
    let
        flush acc chunk =
            if chunk == "" then
                acc

            else
                Html.text chunk :: acc

        step c ( acc, chunk ) =
            if c == '/' || c == '.' || c == '_' || c == '-' then
                ( Html.node "wbr" [] [] :: flush acc (chunk ++ String.fromChar c), "" )

            else
                ( acc, chunk ++ String.fromChar c )

        ( done, rest ) =
            String.foldl step ( [], "" ) words
    in
    List.reverse (flush done rest)
