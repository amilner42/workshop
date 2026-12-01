module Workshop.Text exposing (Run(..), tokens, view)

{-| A Workshop message's words, drawn as text and never as markup
(docs/client.md): `backticked` spans in the mono face, and http(s)
addresses as links that open apart (`rel="noopener noreferrer"`).
Everything is tokenised here and drawn with `Html.text`, so nothing a
message says can become HTML; line breaks are kept by the style.
-}

import Html exposing (Html)
import Html.Attributes exposing (class, href, rel, target)


type Run
    = Plain String
    | Code String
    | Link String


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
    tokens text
        |> List.map
            (\run ->
                case run of
                    Plain words ->
                        Html.text words

                    Code words ->
                        Html.code [ class "ws-code" ] (breakable words)

                    Link url ->
                        Html.a [ href url, target "_blank", rel "noopener noreferrer", class "ws-link" ] (breakable url)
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
