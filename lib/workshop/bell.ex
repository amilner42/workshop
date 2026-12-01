defmodule Workshop.Bell do
  @moduledoc """
  The Workshop's entries for the host's notification bell
  (docs/workshop.md, "The bell"): a thread where the agent wrote (a
  message or an approval card), or where someone left the reader a note
  (an aside that tags them), since the reader last read it, its subject
  the thread id, opening the thread. Only a role-holder has any, and only
  a reader the host names (never through a read-only view). Read by
  opening the thread, or by the bell's own mark (up to the moment it
  showed). The bell itself is `Workshop.Bell` in the client half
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
  The words: "<name> left you a note" for a note (an aside tagging the
  reader, newer than the agent's news there), "The agent asks to ship" for
  a card still waiting, else "The agent wrote"; the thread's title
  beneath. `note` is true for a note.
  """
  def note(bell) do
    id = Integer.to_string(bell.thread_id)
    by = Map.get(bell, :note_by)

    line =
      cond do
        is_binary(by) -> by <> " left you a note"
        bell.approval -> "The agent asks to ship"
        true -> "The agent wrote"
      end

    %{
      kind: kind(),
      subject: id,
      note: is_binary(by),
      line: line,
      sub: bell.title,
      path: Config.page_path() <> "/t/" <> id,
      latest_ms: bell.latest_ms,
      unread: bell.unread,
      card: bell.approval
    }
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
        user_id |> @store.bell_notes(clamp_ms(before_ms), limit) |> Enum.map(&note/1)

      _ ->
        []
    end
  end

  @doc """
  The bell's mark for one thread, up to `at_ms`: only a role-holder's; a
  subject that is not a bounded whole number names nothing, and the
  moment is clamped.
  """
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
      {:ok, {user_id, _}} -> @store.bell_unread(user_id)
      _ -> 0
    end
  end
end
