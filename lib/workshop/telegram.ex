defmodule Workshop.Telegram do
  @moduledoc """
  An owner's Telegram (docs/workshop.md, "Telegram"): the rules, pure.

  An owner pastes their own bot's token; the server asks Telegram who the
  bot is (`getMe`), seals the token (`Workshop.Telegram.Vault`) and gives
  a pairing code. The owner sends the code to the bot in a private chat;
  the server reads the bot's recent messages (`getUpdates`) for that code
  and binds that chat. Only the code binds: a stranger who writes to the
  bot never becomes the destination. From then on, each bell entry the
  owner's bell gets (`Workshop.Bell.rang/1`) is also one plain-text
  message there: what the bell line says, the thread's title, the link
  to it from the host's public origin, and, when the owner turns it on,
  the bell's excerpt. Nothing else: never a card's body, never words the
  owner's bell does not show them.
  """

  alias Workshop.Config

  @token ~r/\A[0-9]{3,20}:[A-Za-z0-9_-]{30,64}\z/

  # No 0/O, 1/I/L: a code read off a screen and typed survives.
  @alphabet ~c"ABCDEFGHJKMNPQRSTUVWXYZ23456789"
  @code_length 8

  @doc "Minutes a pairing code lives."
  def code_minutes, do: 15

  @doc "Settings acts (connect, a code, a check, a switch, remove) one owner may make a minute: each may call Telegram."
  def acts_per_minute, do: 30

  @doc "How many of the bot's latest updates a check reads."
  def updates_read, do: 100

  @doc "A bot token's shape: digits, a colon, 30 to 64 URL-safe characters. Anything else never reaches a path."
  def token?(token) when is_binary(token), do: Regex.match?(@token, token)
  def token?(_), do: false

  @doc "Whether this host has turned Telegram on: a secret to seal tokens with and a public origin for links."
  def available?, do: Workshop.Telegram.Vault.ready?() and Config.public_origin() != nil

  @doc """
  A fresh pairing code (8 characters from 31, about 40 bits, each drawn
  by rejection sampling so none is likelier than another) and its digest
  (`hash_code/1`, all that is stored).
  """
  def new_code do
    code = draw(@code_length, "")
    {code, hash_code(code)}
  end

  # Bytes past the largest multiple of the alphabet's size would favour
  # its first letters: they are thrown back.
  @limit div(256, length(@alphabet)) * length(@alphabet)

  defp draw(0, code), do: code

  defp draw(n, code) do
    case :crypto.strong_rand_bytes(1) do
      <<b>> when b < @limit ->
        draw(n - 1, code <> <<Enum.at(@alphabet, rem(b, length(@alphabet)))>>)

      _ ->
        draw(n, code)
    end
  end

  @doc """
  A code's digest, as stored and compared: an HMAC-SHA256 under a key
  derived from the host's secret (`Workshop.Telegram.Vault.code_mac/1`,
  its own derivation, not the sealing key), so a stored digest, a row or a
  query log, cannot be turned back into the code by trying all 2^40.
  """
  def hash_code(code) when is_binary(code), do: Workshop.Telegram.Vault.code_mac(code)

  @doc """
  The words a message carries as a code: the message itself, or what
  follows `/start ` (the deep link `t.me/<bot>?start=<code>` sends that),
  trimmed and upper-cased; nil for anything longer than a code could be.
  """
  def candidate(text) when is_binary(text) do
    words =
      case String.trim(text) do
        "/start " <> rest -> String.trim(rest)
        other -> other
      end

    if byte_size(words) <= 32, do: String.upcase(words), else: nil
  end

  def candidate(_), do: nil

  @doc """
  The chat that sent the code, among a `getUpdates` answer's updates: a
  message (never an edit, a channel post or anything else) in a
  **private** chat, from a person (not a bot), whose words are the code.
  Each candidate's digest is compared with the stored one in constant time
  (`Plug.Crypto.secure_compare/2`). `{:ok, chat_id}` or `:none`.
  """
  def find_chat(updates, code_hash) when is_list(updates) and is_binary(code_hash) do
    Enum.find_value(updates, :none, fn
      %{
        "message" =>
          %{
            "chat" => %{"id" => chat_id, "type" => "private"},
            "text" => text
          } = message
      }
      when is_integer(chat_id) ->
        from_person? = not match?(%{"from" => %{"is_bot" => true}}, message)

        with true <- from_person?,
             words when is_binary(words) <- candidate(text),
             true <- Plug.Crypto.secure_compare(hash_code(words), code_hash) do
          {:ok, chat_id}
        else
          _ -> nil
        end

      _ ->
        nil
    end)
  end

  def find_chat(_, _), do: :none

  @doc """
  One Telegram message for one bell entry (`Workshop.Bell.note/1` or
  `agent_note/1`), plain text (sent with no `parse_mode`, so nothing in a
  title is ever markup): the bell's line (who wrote, or what happened),
  the thread's title (the entry's `sub`), the bell's excerpt only when
  `excerpt?`, and the link to the entry's path from the host's public
  origin. Nothing that is not the entry's.
  """
  def text(entry, excerpt?, origin) when is_binary(origin) do
    words =
      [entry.line, entry.sub] ++
        if(excerpt? and is_binary(entry.excerpt) and entry.excerpt != "",
          do: [entry.excerpt],
          else: []
        )

    # Only the last line is a link: every line of people's or an agent's
    # words is defanged, so nothing in a title or an excerpt becomes one.
    (Enum.map(words, &(&1 |> one_line() |> defang())) ++ [one_line(origin <> entry.path)])
    |> Enum.join("\n")
  end

  @doc """
  Words made unlinkable in a Telegram message sent with no `parse_mode`
  (docs/workshop.md, "Telegram"). Telegram still detects links, `@names`,
  `/commands` and `t.me/...` in plain text, so a title or an excerpt (a
  member's or an agent's words) could otherwise put a tappable link in an
  owner's own bot chat. Rather than rely on an invisible character that
  Telegram's detector may or may not skip (unverifiable without its real
  API), the ASCII characters those entities are made of are replaced
  where they would join one, by visible stand-ins:

    * `://` becomes `[:]//`;
    * a dot between two non-space characters (`.`, and the dots IDNA reads
      as one: U+3002, U+FF0E, U+FF61) becomes `[.]`, so no domain, bare
      or not, remains (`t.me`, `evil.com`, `xn--...`);
    * `@` before a letter, digit or `_` becomes the fullwidth `＠` (U+FF20);
    * `/` that begins a word before a letter becomes the fullwidth `／`
      (U+FF0F).

  The words stay readable; only the final line, the link to the entry
  built from the host's origin, is left as it is.
  """
  def defang(words) when is_binary(words) do
    words
    |> String.replace("://", "[:]//")
    |> then(&Regex.replace(~r/(?<=\S)[.\x{3002}\x{FF0E}\x{FF61}](?=\S)/u, &1, "[.]"))
    |> then(&Regex.replace(~r/@(?=[\p{L}\p{N}_])/u, &1, "\u{FF20}"))
    |> then(&Regex.replace(~r/(?<![\p{L}\p{N}_])\/(?=[\p{L}\p{N}_])/u, &1, "\u{FF0F}"))
  end

  defp one_line(words), do: String.replace(words, ~r/[\x00-\x1f\x7f]+/, " ")

  @doc "What the owner gets once paired: proof the chat works."
  def hello(origin), do: "Connected: the Workshop's bell at " <> origin <> " will ring here."

  @doc """
  What a Telegram error's answer asks: `{:retry_after, seconds}` (429, its
  `parameters.retry_after`), `:refused` (401, 403: the token revoked, the
  bot blocked or the chat gone; delivery stops), `:retry` (5xx), `:drop`
  (anything else).
  """
  def outcome(200, %{"ok" => true}), do: :ok

  def outcome(429, body) do
    case body do
      %{"parameters" => %{"retry_after" => s}} when is_integer(s) and s > 0 -> {:retry_after, s}
      _ -> :retry
    end
  end

  def outcome(status, _) when status in [401, 403], do: :refused
  def outcome(status, _) when status >= 500, do: :retry
  def outcome(_, _), do: :drop
end
