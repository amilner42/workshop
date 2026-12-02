defmodule Workshop.Handlers.Agent do
  @moduledoc """
  The Workshop's doors for the agent (docs/workshop.md, "The API"), under
  `<path>/agent`, behind a bearer token (`Workshop.Web.AgentDoor` asks
  `admit/4` first):

      GET  inbox?after=&wait=      people's messages and card answers after the cursor (long poll)
      POST messages                {thread_id | title, text, replies?, kind?} (+ up to 10 images)
      POST approvals               {thread_id, title, body, ref} (+ up to 10 images)
      PUT  status                  {thread_id, state, text}
      POST threads/:id/title       {title}: the thread's default name, until a person names it
      GET  threads?before=         a page: cards waiting for an owner first, then newest activity
      GET  threads/:id?before=     a thread's messages, paged back
      GET  files/:id               an image
      GET  approvals/:id           a card's facts (the only approval check)
      POST approvals/:id/spend     the approval is used: spent, once
      POST approvals/:id/withdraw  a pending card taken back: never answered

  There is no door that answers a card: only an owner's tap does
  (`Workshop.Handlers.People.answer_json/3`), and the inbox carries the
  card's state as the server's fact (`approved_by_owner`), never as words.

  An aside (a person's message that tags someone) is never the agent's:
  no door here returns one, its files, its words in a preview or a title,
  its id as a cursor, or its moment as a thread's activity; a thread
  holding nothing but asides is not there (404, as an unknown id). Tags,
  reactions and typing are people's alone and reach no door here.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.Handlers.People
  alias Workshop.{Rules, Wire}

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  @doc "The shortest token that opens the agent's doors."
  def min_token, do: 32
  @doc "The longest an inbox read waits, in seconds."
  def max_wait_s, do: 25
  def inbox_limit, do: 100
  def per_minute_token, do: 240
  def per_minute_source, do: 240

  @doc """
  Whether a request is the agent: a configured token of at least
  `min_token/0` bytes, and a presented one equal to it by `equal` (a
  constant-time compare, `Plug.Crypto.secure_compare/2`).
  """
  def authorized?(configured, presented, equal)
      when is_binary(configured) and is_binary(presented),
      do: byte_size(configured) >= 32 and equal.(configured, presented)

  def authorized?(_configured, _presented, _equal), do: false

  @doc "The token from an `Authorization` header: `Bearer <token>`, nothing else."
  def bearer("Bearer " <> token) do
    case Workshop.Text.trim(token) do
      "" -> nil
      t -> t
    end
  end

  def bearer(_), do: nil

  @doc "The budget, by address first (a wrong token spends it too), then by the token."
  def buckets(source, authorized?) do
    by_source = {"workshop_agent:" <> source <> ":minute", per_minute_source(), 60}

    if authorized?,
      do: [by_source, {"workshop_agent:token:minute", per_minute_token(), 60}],
      else: [by_source]
  end

  @doc """
  The door: 404 for no configured token, a short one, no header or a wrong
  one (the agent API does not exist for them); 429 past a minute's budget.
  """
  def admit(configured, header, source, equal) do
    ok? = authorized?(configured, bearer(header), equal)

    if configured in [nil, ""] do
      {:error, Rules.not_found()}
    else
      # A wrong token still spends from its address's budget, but is always
      # told 404, over the budget or not: a 429 would tell a stranger the
      # API is switched on.
      spent = Workshop.Limiter.allow(buckets(source, ok?))

      case {ok?, spent} do
        {false, _} -> {:error, Rules.not_found()}
        {true, :ok} -> :ok
        {true, {:refused, _, s}} -> {:error, {:limited, "rate_limited", "Slow down.", max(s, 1)}}
      end
    end
  end

  defp parse_int(raw, fallback) do
    case raw && Rules.parse_bounded(raw) do
      {:ok, n} -> n
      _ -> fallback
    end
  end

  @doc """
  `GET inbox?after=&wait=`: `{messages, cursor, latest_id}`. People's
  messages and the owners' card answers with an id after `after`, across
  every thread, oldest first. None yet and `wait` > 0 (up to 25 s): it
  listens for the next one and asks once more when it comes or the wait
  ends. `cursor` is the newest id returned (else `after`); `latest_id`
  the newest message of all, for a first cursor.
  """
  def inbox_json(raw_after, wait) do
    cursor0 = max(parse_int(raw_after, 0), 0)
    wait_s = parse_int(wait, 0) |> max(0) |> min(max_wait_s())
    if wait_s > 0, do: @store.subscribe_inbox()

    found =
      case {@store.inbox(cursor0, inbox_limit()), wait_s} do
        {[], w} when w > 0 ->
          @store.await_inbox(w * 1000)
          @store.inbox(cursor0, inbox_limit())

        {found, _} ->
          found
      end

    titles = People.titles(found)
    cursor = Enum.reduce(found, cursor0, &max(&2, &1.id))

    {:ok,
     ok([
       {"messages",
        Enum.map(found, &Wire.agent_message_json(&1, Map.get(titles, &1.thread_id, "")))},
       {"cursor", cursor},
       {"latest_id", max(@store.latest_id(), cursor)}
     ])}
  end

  # The agent's view of a thread: nil (404) while it holds only asides.
  defp find_thread(id) when is_integer(id) and id > 0 do
    case @store.agent_thread(id) do
      nil -> {:error, Rules.not_found()}
      thread -> {:ok, thread}
    end
  end

  defp find_thread(_), do: {:error, Rules.not_found()}

  # The thread a post goes to: `thread_id`'s, or a new one titled `title`
  # (else from the words), made by nobody (the agent).
  defp target(nil, title, text) do
    {:ok,
     @store.create_thread(
       (title && Rules.check_title(title)) || Rules.title_from(text),
       nil,
       false
     )}
  end

  defp target(id, _title, _text), do: find_thread(id)

  # A thread id as JSON sends it (a number) or as a multipart form does (a
  # string of digits; any other string is no thread, 0); null or missing is
  # none; any other type is not a request.
  defp thread_id_field(body) do
    case Map.fetch(body, "thread_id") do
      :error ->
        {:ok, nil}

      {:ok, nil} ->
        {:ok, nil}

      {:ok, id} when is_integer(id) ->
        {:ok, id}

      {:ok, raw} when is_binary(raw) ->
        case Rules.parse_bounded(raw) do
          {:ok, id} -> {:ok, id}
          :error -> {:ok, 0}
        end

      _ ->
        :error
    end
  end

  defp optional(body, key, default, ok?) do
    case Map.fetch(body, key) do
      :error -> {:ok, default}
      {:ok, value} -> if ok?.(value), do: {:ok, value}, else: :error
    end
  end

  defp strings?(list), do: is_list(list) and Enum.all?(list, &is_binary/1)

  defp decode_post(%{} = body) do
    with {:ok, thread_id} <- thread_id_field(body),
         {:ok, title} <- optional(body, "title", nil, &(is_nil(&1) or is_binary(&1))),
         {:ok, text} <- optional(body, "text", "", &is_binary/1),
         {:ok, replies} <- optional(body, "replies", [], &strings?/1),
         {:ok, kind} <- optional(body, "kind", "text", &is_binary/1) do
      {:ok, {thread_id, title, text, replies, kind}}
    else
      _ -> {:error, invalid("That is not a request.")}
    end
  end

  defp decode_post(_), do: {:error, invalid("That is not a request.")}

  @doc """
  `POST messages {thread_id | title, text, replies?, kind?}` (JSON), or
  the same fields as a multipart form with up to ten `images[]` (`files`:
  their bytes), checked as a person's message's are but the count, and
  within the Workshop's store (checked again under its lock with the
  write). `{message, thread}`. `kind` is `text` (the default) or `status`
  (a quiet line); up to four quick replies of 1 to 40 characters; the
  words may be empty only with an image.
  """
  def post_json(body, files, now_ms) do
    with {:ok, {thread_id, title, text, replies, kind}} <- decode_post(body),
         {:ok, kind} <- post_kind(kind),
         {:ok, uploads} <- checked_images(files),
         {:ok, text} <- validated(Rules.check_text(text, uploads != [])),
         {:ok, replies} <- validated(Rules.check_replies(replies)),
         # A first look, so a refused post makes no empty thread; the real
         # check is the write's own, under the store's lock.
         :ok <- store_room(uploads),
         {:ok, thread} <- target(thread_id, title, text),
         {:ok, message} <-
           post_in_store(%{
             thread_id: thread.id,
             user_id: nil,
             kind: kind,
             body: text,
             replies: replies,
             card: nil,
             answer_of: nil,
             uploads: uploads
           }) do
      People.announce_message(thread, message, nil)
      thread = @store.agent_thread(thread.id) || thread

      {:ok,
       ok([
         {"message", Wire.agent_message_json(message, thread.title)},
         {"thread", Wire.thread_json(thread, 0, now_ms)}
       ])}
    end
  end

  defp post_kind("text"), do: {:ok, "text"}
  defp post_kind("status"), do: {:ok, "status"}
  defp post_kind(_), do: {:error, invalid("A kind is text or status.")}

  defp validated({:ok, value}), do: {:ok, value}
  defp validated({:error, sentence}), do: {:error, invalid(sentence)}

  @doc """
  `POST approvals {thread_id, title, body, ref}` with up to ten images,
  under a message's checks: a card, pending until an owner answers it.
  Each field arrives as a string or nil (the controller's reading of the
  form or the JSON). `{message}`.
  """
  def approval_json(thread_id, title, body, ref, files) do
    with {:ok, thread} <- find_thread(parse_int(thread_id, 0)),
         {:ok, title} <- card_title(title),
         {:ok, body} <- validated(Rules.check_text(body || "", true)),
         {:ok, ref} <- validated(Rules.check_ref(ref || "")),
         {:ok, uploads} <- checked_images(files),
         :ok <- ref_free(ref),
         :ok <- store_room(uploads),
         {:ok, message} <-
           post_in_store(%{
             thread_id: thread.id,
             user_id: nil,
             kind: "approval",
             body: body,
             replies: [],
             card: {title, ref},
             answer_of: nil,
             uploads: uploads
           }) do
      People.announce_message(thread, message, nil)
      {:ok, ok([{"message", Wire.agent_message_json(message, thread.title)}])}
    end
  end

  defp card_title(nil), do: {:error, invalid("A card needs a title.")}

  defp card_title(title) do
    case Rules.one_line(title, Rules.max_card_title()) do
      "" -> {:error, invalid("A card needs a title.")}
      t -> {:ok, t}
    end
  end

  defp ref_free(ref) do
    if @store.card_ref_taken?(ref),
      do: {:error, {:conflict, "ref_taken", "A card already has that ref."}},
      else: :ok
  end

  # The agent's files under a person's checks, in a person's functions,
  # with one difference: up to ten.
  defp checked_images(files) do
    with :ok <- sizes_json(Enum.map(files, &byte_size/1)) do
      People.check_images_up_to(
        files,
        Rules.max_agent_images(),
        People.too_many_agent_images_message()
      )
      |> validated()
    end
  end

  @doc """
  The agent's files' sizes on disk, before a byte is read (the controller
  asks it): up to ten, each at most 6 MB, 24 MB together.
  """
  def sizes_json(sizes) do
    case People.check_sizes_up_to(
           sizes,
           Rules.max_agent_images(),
           People.too_many_agent_images_message()
         ) do
      :ok -> :ok
      {:error, sentence} -> {:error, invalid(sentence)}
    end
  end

  # The agent has no account, so no day's budget: its images count against
  # the Workshop's whole store (the 2 GB everyone's images share).
  defp store_check(usage, uploads) do
    Rules.budget(%{usage | day_messages: 0, day_bytes: 0}, People.upload_bytes(uploads))
  end

  @doc "A multipart post with a file under any name but `images[]` (or the older `image`)."
  def stray_file, do: invalid("Images go in images[] (or image), ten at most.")

  defp store_room(uploads) do
    case store_check(@store.usage(""), uploads) do
      :ok -> :ok
      {:error, sentence} -> {:error, People.over_budget(sentence)}
    end
  end

  # The write, with the store's budget checked again inside its own
  # transaction under the store's lock.
  defp post_in_store(draft) do
    case @store.post_budgeted(draft, &store_check(&1, draft.uploads)) do
      {:ok, message} -> {:ok, message}
      {:error, sentence} -> {:error, People.over_budget(sentence)}
    end
  end

  defp a_card(raw_id) do
    with {:ok, id} <- bounded(raw_id),
         %{kind: "approval", card: %{} = card} = message <- @store.message(id) do
      {:ok, id, message, card}
    else
      _ -> {:error, Rules.not_found()}
    end
  end

  defp bounded(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, id} -> {:ok, id}
      :error -> :error
    end
  end

  @doc """
  `GET approvals/:message_id`: the card's server facts
  (`Workshop.Wire.card_fact_json/1`). Anything but a card is 404. This,
  read by the card id the agent got back when it posted, is the only
  approval there is (`bin/workshop approved`).
  """
  def card_json(raw_id) do
    case Rules.parse_bounded(raw_id) do
      {:ok, id} when id > 0 ->
        case @store.message(id) do
          %{kind: "approval", card: %{}} = message ->
            {:ok, ok([{"approval", Wire.card_fact_json(message)}])}

          _ ->
            {:error, Rules.not_found()}
        end

      _ ->
        {:error, Rules.not_found()}
    end
  end

  @doc """
  `PUT status {thread_id, state, text}`: what the agent is doing in a
  thread, shown under its title for fifteen minutes unless said again;
  `idle` clears it. `{status}`.
  """
  def status_json(body, now_ms) do
    with {:ok, {thread_id, state, text}} <- decode_status(body),
         {:ok, thread} <- find_thread(thread_id),
         {:ok, status} <- validated(Rules.check_status(state, text, now_ms)) do
      @store.set_status(thread.id, status)
      said = Wire.status_json(status, now_ms)
      payload = object([{"thread_id", thread.id}, {"status", said}, {"kind", "status"}])
      @store.announce({:thread, thread.id, "status", payload})
      @store.announce({:lobby, payload})
      {:ok, ok([{"status", said}])}
    end
  end

  @doc """
  `POST threads/:id/title {title}`: the agent names a thread
  (docs/workshop.md, "Thread names"), with a title's own rules
  (`Workshop.Rules.check_title/1`). Only while no person has named it: a
  thread a person named (a title they typed, or a rename) is 409
  `named`, and keeps its name. Announced as any rename (the thread's
  `thread` event, the lobby's `thread` line); it is not a message, so it
  moves no unread count, no bell and no activity. `{thread}`.
  """
  def rename_json(raw_id, body, now_ms) do
    with {:ok, thread} <- find_thread(parse_int(raw_id, 0)),
         {:ok, title} <- title_field(body),
         title when is_binary(title) <-
           Rules.check_title(title) || {:error, invalid("Give it a name.")},
         :ok <- agent_rename(thread.id, title) do
      thread = %{thread | title: title}
      @store.announce({:thread, thread.id, "thread", Wire.thread_json(thread, 0, now_ms)})

      @store.announce(
        {:lobby, object([{"thread_id", thread.id}, {"title", title}, {"kind", "thread"}])}
      )

      {:ok, ok([{"thread", Wire.thread_json(thread, 0, now_ms)}])}
    end
  end

  defp title_field(%{"title" => title}) when is_binary(title), do: {:ok, title}
  defp title_field(_), do: {:error, invalid("That is not a request.")}

  defp agent_rename(id, title) do
    case @store.agent_rename_thread(id, title) do
      :ok -> :ok
      :named -> {:error, {:conflict, "named", named_message()}}
    end
  end

  @doc "The agent's rename of a thread a person named."
  def named_message, do: "A person named this thread."

  defp decode_status(%{"thread_id" => id, "state" => state} = body)
       when is_integer(id) and is_binary(state) do
    case optional(body, "text", "", &is_binary/1) do
      {:ok, text} -> {:ok, {id, state, text}}
      :error -> {:error, invalid("That is not a request.")}
    end
  end

  defp decode_status(_), do: {:error, invalid("That is not a request.")}

  @doc """
  `GET threads?before=`: `{threads, more}`, a page of the list: first
  every thread with a card still waiting for an owner (`pending_card`),
  archived or not, then the threads not archived, newest activity first;
  `more` is the next page's cursor or null.
  """
  def threads_json(before, now_ms) do
    {shown, next} = People.list_page(nil, true, People.parse_cursor(before))

    {:ok,
     ok([
       {"threads", Enum.map(shown, &Wire.listed_json(&1, now_ms, false))},
       {"more", next && People.cursor_to_string(next)}
     ])}
  end

  @doc "`GET threads/:id?before=`: `{thread, messages, more}`, in the inbox's shape, oldest first, fifty a page."
  def thread_json(raw_id, before, now_ms) do
    with {:ok, thread} <- find_thread(parse_int(raw_id, 0)) do
      before = max(parse_int(before, 0), 0)
      page = @store.messages(thread.id, before, People.page_size() + 1, agent: true)
      more? = length(page) > People.page_size()
      page = if more?, do: Enum.drop(page, 1), else: page

      {:ok,
       ok([
         {"thread", Wire.thread_json(thread, 0, now_ms)},
         {"messages", Enum.map(page, &Wire.agent_message_json(&1, thread.title))},
         {"more", more?}
       ])}
    end
  end

  @doc """
  `POST approvals/:message_id/spend`: the agent has used this approval. The
  card is spent from then on, once: a second call keeps the first time.
  Only a card an owner approved can be spent (409 otherwise); anything
  that is not a card is 404. `{approval}`, the card's facts.
  """
  def spend_json(raw_id) do
    with {:ok, id, message, card} <- a_card(raw_id) do
      if Wire.approved_by_owner?(card) do
        @store.spend(id)
        spent = @store.message(id) || message
        {:ok, ok([{"approval", Wire.card_fact_json(spent)}])}
      else
        {:error, {:conflict, "not_approved", "Only an approved card is spent."}}
      end
    end
  end

  @doc """
  `POST approvals/:message_id/withdraw`: the agent no longer wants this
  card answered. Only a pending card is withdrawn (an answered one is
  409); a second call on a withdrawn card is the same answer (it keeps the
  first time); anything that is not a card is 404. The write is `WHERE
  approval_state = 'pending'`, as an owner's answer is, so of a tap and a
  withdrawal at once only one lands. `{approval}`.
  """
  def withdraw_json(raw_id) do
    with {:ok, id, message, card} <- a_card(raw_id),
         {:ok, wrote?} <- withdraw(id, card.state) do
      withdrawn = @store.message(id) || message

      if wrote? do
        @store.announce({:thread, withdrawn.thread_id, "card", Wire.message_json(withdrawn, nil)})

        @store.announce(
          {:lobby, object([{"thread_id", withdrawn.thread_id}, {"kind", "withdrawn"}])}
        )
      end

      {:ok, ok([{"approval", Wire.card_fact_json(withdrawn)}])}
    end
  end

  defp withdraw(_id, "withdrawn"), do: {:ok, false}

  defp withdraw(id, "pending") do
    if @store.withdraw(id) do
      {:ok, true}
    else
      # An owner's tap landed first.
      case @store.message(id) do
        %{card: %{state: "withdrawn"}} -> {:ok, false}
        _ -> not_pending()
      end
    end
  end

  defp withdraw(_id, _state), do: not_pending()

  defp not_pending,
    do: {:error, {:conflict, "not_pending", "Only a card still waiting is withdrawn."}}

  @doc "`GET files/:id`: an image; never one an aside holds (404, as one not there)."
  def file(raw_id) do
    case Rules.parse_bounded(raw_id) do
      {:ok, id} when id > 0 ->
        case @store.image(id, agent: true) do
          nil -> {:error, Rules.not_found()}
          stored -> {:ok, stored}
        end

      _ ->
        {:error, Rules.not_found()}
    end
  end
end
