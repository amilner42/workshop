defmodule Workshop.Bell do
  @moduledoc """
  The Workshop's entries for the host's notification bell
  (docs/workshop.md, "The bell"): a thread where the agent wrote (a
  message or an approval card), or where someone left the reader a note
  (an aside that tags them), since the reader last read it, its subject
  the thread id, opening the thread. Only a role-holder has any, and only
  a reader the host names (never through a read-only view). Read by
  opening the thread, or by the bell's own mark (up to the moment it
  showed). Also, for every owner (and the person it is about), each time
  someone adds, asks for, approves, declines or removes an agent
  (`agent_note/1`, subject `agent-<event id>`, opening the "My agent"
  panel): an agent never appears quietly. And each truth disputed,
  corrected or, pinned, replaced (`truth_note/1`, subject `truth-<event
  id>`, kind `truth`; docs/workshop.md, "Truths"). The bell itself is
  `Workshop.Bell` in the client half
  (elm/src/Workshop/Bell.elm), on the people's `GET <path>/bell` and
  `POST <path>/bell/read` (`Workshop.Handlers.People.bell_json/2`); a
  host may also draw its own from these.
  """

  alias Workshop.{Config, Rules}

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  @doc "The kind the host's bell files these under."
  def kind, do: "workshop"

  @doc """
  The latest moment a cursor may name: the last millisecond of the year
  9999. A number past it (or below zero) is clamped, so the statement's
  bigint and its `to_timestamp` never see one Postgres refuses.
  """
  def max_ms, do: 253_402_300_799_999

  def clamp_ms(ms) when is_integer(ms), do: ms |> max(0) |> min(max_ms())
  def clamp_ms(_), do: 0

  @doc """
  The words (and `excerpt/1`, what rang): for a reaction note (someone reacted to the reader's text,
  newer than the other news there) `reacted_line/1`; "<name> left you a
  note" for a note (an aside tagging the reader, newer than the agent's
  news there), "The agent asks to ship" for a card still waiting, else
  "The agent wrote"; the thread's title beneath. `note` is true for a
  note of either kind.
  """
  def note(bell) do
    id = Integer.to_string(bell.thread_id)
    by = Map.get(bell, :note_by)
    reacted = Map.get(bell, :reacted_by)

    line =
      cond do
        is_binary(reacted) -> reacted_line(bell)
        is_binary(by) -> by <> " left you a note"
        bell.approval -> "The agent asks to ship"
        true -> "The agent wrote"
      end

    %{
      kind: kind(),
      subject: id,
      note: is_binary(by) or is_binary(reacted),
      line: line,
      excerpt: excerpt(bell),
      sub: bell.title,
      path: Config.page_path() <> "/t/" <> id,
      latest_ms: bell.latest_ms,
      unread: bell.unread,
      card: bell.approval
    }
  end

  @doc """
  What rang, in a few words: the first line of the agent's text (a card's
  title), "<name>: <first line>" for a tag note, "<glyph> <first line>" of
  the text reacted to for a reaction note; "Photo" for words that are only
  an image. At most `Workshop.Wire.preview_chars/0` characters, as the
  list's preview; the client cuts it to one line.
  """
  def excerpt(bell) do
    words =
      case first_line(Map.get(bell, :words, "")) do
        "" -> "Photo"
        line -> line
      end

    cond do
      is_binary(Map.get(bell, :reacted_by)) ->
        glyph =
          Enum.find_value(Rules.reactions(), "", fn {k, g, _} -> k == bell.reaction && g end)

        String.trim(glyph <> " " <> words)

      is_binary(Map.get(bell, :note_by)) ->
        bell.note_by <> ": " <> words

      true ->
        words
    end
  end

  defp first_line(words) do
    words
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.find("", &(&1 != ""))
    |> Workshop.Text.slice(0, Workshop.Wire.preview_chars())
  end

  @doc """
  A reaction note's words: "<name> reacted <glyph> to your message", or,
  when more people reacted since the reader last looked, "<name> and N
  others reacted to your messages" (`<name>` the newest).
  """
  def reacted_line(bell) do
    case Map.get(bell, :reactors, 1) do
      n when n >= 2 ->
        others = if n == 2, do: "1 other", else: "#{n - 1} others"
        "#{bell.reacted_by} and #{others} reacted to your messages"

      _ ->
        glyph =
          Enum.find_value(Rules.reactions(), "", fn {k, g, _} -> k == bell.reaction && g end)

        mine = if Map.get(bell, :reacted_messages, 1) > 1, do: "messages", else: "message"
        "#{bell.reacted_by} reacted #{glyph} to your #{mine}"
    end
  end

  @doc """
  The reader's entries, newest first, each older than `before_ms` (0:
  now), at most `limit`: `[%{kind, subject, note, line, sub, path,
  latest_ms, unread, card}]` (`card`: the line is a card still waiting;
  `note`: someone left the reader a note). Nothing for a reader without a
  role.
  """
  def notes(reader, before_ms \\ 0, limit \\ 50) do
    case Rules.enter(reader) do
      {:ok, {user_id, _}} ->
        threads = user_id |> @store.bell_notes(clamp_ms(before_ms), limit) |> Enum.map(&note/1)

        agents =
          user_id
          |> @store.agent_bell_notes(clamp_ms(before_ms), limit)
          |> Enum.map(&agent_note/1)

        truths =
          user_id
          |> Workshop.Truths.Store.bell_notes(clamp_ms(before_ms), limit)
          |> Enum.map(&truth_note/1)

        (threads ++ agents ++ truths)
        |> Enum.sort_by(& &1.latest_ms, :desc)
        |> Enum.take(limit)

      _ ->
        []
    end
  end

  @doc """
  An agent event as a bell entry: "<name> added an agent", "<name> asked
  for an agent", "<name> approved <name>'s request", "<name> declined
  <name>'s request", "<name> removed <name>'s agent", an excerpt saying
  what it means; "My agent" under it, the path the panel's. Never a token:
  an event holds none.
  """
  def agent_note(event) do
    actor = event.actor || "Someone"
    subject = event.subject || "someone"

    line =
      case event.kind do
        "added" -> actor <> " added an agent"
        "requested" -> actor <> " asked for an agent"
        "approved" -> actor <> " approved " <> subject <> "'s request for an agent"
        "declined" -> actor <> " declined " <> subject <> "'s request for an agent"
        "removed" -> actor <> " removed " <> subject <> "'s agent"
        "cancelled" -> actor <> " cancelled " <> subject <> "'s approval for an agent"
      end

    excerpt =
      case event.kind do
        "added" -> actor <> "'s agent: it builds and hands over, and cannot ship"
        "requested" -> "Approve or decline it in My agent"
        "approved" -> subject <> " may now show their agent's token, once"
        "declined" -> "No agent for " <> subject
        "removed" -> subject <> "'s agent: its token stopped, its threads are the main agent's"
        "cancelled" -> "No agent for " <> subject <> " until they ask again"
      end

    %{
      kind: kind(),
      subject: "agent-" <> Integer.to_string(event.id),
      note: false,
      line: line,
      excerpt: excerpt,
      sub: "My agent",
      path: Config.page_path() <> "/agent",
      latest_ms: event.latest_ms,
      unread: event.unread,
      card: false
    }
  end

  @doc """
  A truth event as a bell entry (docs/workshop.md, "Truths", the bell):
  "<name> says a truth is wrong", "A truth was corrected", "A pinned truth
  was replaced"; the truth's line as the excerpt, the thread's title
  under it, the path the thread. `kind` "truth", subject `truth-<id>`.
  """
  def truth_note(event) do
    line =
      case event.kind do
        "disputed" -> (event.actor || "Someone") <> " says a truth is wrong"
        "flagged" -> (event.actor || "An agent") <> " flagged a truth"
        "resolved" -> "A truth was corrected"
        "pin_dropped" -> "A pinned truth was replaced"
      end

    path =
      case event.thread_id do
        nil -> Config.page_path()
        id -> Config.page_path() <> "/t/" <> Integer.to_string(id)
      end

    %{
      kind: "truth",
      subject: "truth-" <> Integer.to_string(event.id),
      note: false,
      line: line,
      excerpt: Workshop.Text.slice(event.line, 0, Workshop.Wire.preview_chars()),
      sub: event.title || "Truths",
      path: path,
      latest_ms: event.latest_ms,
      unread: event.unread,
      card: false
    }
  end

  @doc """
  The bell's mark for one thread, up to `at_ms`: only a role-holder's; a
  subject that is not a bounded whole number names nothing, and the
  moment is clamped.
  """
  def mark(reader, "agent-" <> raw, _at_ms) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         {:ok, event_id} <- Rules.parse_bounded(raw) do
      @store.mark_agent_events(user_id, event_id)
    end

    :ok
  end

  def mark(reader, "truth-" <> raw, _at_ms) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         {:ok, event_id} <- Rules.parse_bounded(raw) do
      Workshop.Truths.Store.mark_events(user_id, event_id)
    end

    :ok
  end

  def mark(reader, subject, at_ms) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         {:ok, thread_id} <- Rules.parse_bounded(subject) do
      @store.bell_mark(user_id, thread_id, clamp_ms(at_ms))
    end

    :ok
  end

  @doc "How many threads have news for the reader (0 without a role)."
  def unread(reader) do
    case Rules.enter(reader) do
      {:ok, {user_id, _}} ->
        @store.bell_unread(user_id) + @store.agent_bell_unread(user_id) +
          Workshop.Truths.Store.bell_unread(user_id)

      _ ->
        0
    end
  end
end
