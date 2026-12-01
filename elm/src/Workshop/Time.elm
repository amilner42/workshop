module Workshop.Time exposing (clock, month, monthNumber, weekday)

{-| The Workshop's time words, shared by the thread and the releases:
"3:15 pm", "Mon", "Nov".
-}

import Time


{-| "3:15 pm", "12:40 am".
-}
clock : Time.Zone -> Int -> String
clock zone at =
    let
        p =
            Time.millisToPosix at

        h =
            Time.toHour zone p

        h12 =
            if modBy 12 h == 0 then
                12

            else
                modBy 12 h
    in
    String.fromInt h12
        ++ ":"
        ++ String.padLeft 2 '0' (String.fromInt (Time.toMinute zone p))
        ++ (if h < 12 then
                " am"

            else
                " pm"
           )


weekday : Time.Weekday -> String
weekday d =
    case d of
        Time.Mon ->
            "Mon"

        Time.Tue ->
            "Tue"

        Time.Wed ->
            "Wed"

        Time.Thu ->
            "Thu"

        Time.Fri ->
            "Fri"

        Time.Sat ->
            "Sat"

        Time.Sun ->
            "Sun"


monthNumber : Time.Month -> Int
monthNumber m =
    case m of
        Time.Jan ->
            1

        Time.Feb ->
            2

        Time.Mar ->
            3

        Time.Apr ->
            4

        Time.May ->
            5

        Time.Jun ->
            6

        Time.Jul ->
            7

        Time.Aug ->
            8

        Time.Sep ->
            9

        Time.Oct ->
            10

        Time.Nov ->
            11

        Time.Dec ->
            12


month : Time.Month -> String
month m =
    case m of
        Time.Jan ->
            "Jan"

        Time.Feb ->
            "Feb"

        Time.Mar ->
            "Mar"

        Time.Apr ->
            "Apr"

        Time.May ->
            "May"

        Time.Jun ->
            "Jun"

        Time.Jul ->
            "Jul"

        Time.Aug ->
            "Aug"

        Time.Sep ->
            "Sep"

        Time.Oct ->
            "Oct"

        Time.Nov ->
            "Nov"

        Time.Dec ->
            "Dec"
