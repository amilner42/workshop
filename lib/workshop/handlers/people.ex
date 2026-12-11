defmodule Workshop.Handlers.People do
  @moduledoc """
  The Workshop's doors for people (docs/workshop.md; under `path`,
  `/papi/workshop` by default):

      GET    /                       the threads, unread counts (?archived=1|all)
      POST   /threads                a new thread and its first message
      GET    /threads/:id?before=    a thread, its messages paged back
      POST   /threads/:id/messages   a message (text, images)
      POST   /threads/:id/title      {title}
      POST   /threads/:id/pin, /unpin  the reader's own pin
      POST   /threads/:id/archive
      POST   /threads/:id/unarchive
      POST   /threads/:id/read       {message_id}
      POST   /messages/:id/answer    {answer: approve|decline}, an owner only
      POST   /messages/:id/react     {reaction}: a person's reaction on or off
      GET    /files/:id              an image
      GET    /bell?before=           the bell's entries and its count
      POST   /bell/read              {items: [{subject, at_ms}]}

  Everybody without a role -- a guest, an account with none, and any
  session the host names no reader for -- is answered 404 at every door,
  the same as an address that names nothing (`Workshop.Rules.enter/1`): the
  Workshop does not exist for them. A member who answers a card is
  answered the same. Every message's author is the session's account,
  never anything the request says.

  Each function answers `{:ok, json_text}` (or `{:ok, data}` where noted)
  or `{:error, error}` (`Workshop.Json`).
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Image, Rules, Wire}

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  @doc "Messages a page of a thread holds."
  def page_size, do: 50
  def per_minute, do: 30
  def per_hour, do: 600
  def limited_message, do: "That's a lot at once. Try again in a minute."
  def too_many_images_message, do: "Up to 4 images."
  def too_many_agent_images_message, do: "Up to 10 images."
  def big_image_message, do: "Each image is 6 MB at most."
  def heavy_message_message, do: "The images on one message are 24 MB at most."
  def not_an_image_message, do: "PNG, JPEG, WebP or GIF only."
  def answered_message, do: "Already answered."
  @doc "Threads a page of the list holds."
  def list_page_size, do: 30
  @doc "What one account may do a minute besides posting: rename, archive, mark read, answer."
  def acts_per_minute, do: 120
  @doc "Uploads (multipart posts) one account may start a minute."
  def uploads_per_minute, do: 20
  def busy_message, do: "One upload at a time. Try again in a moment."
  @doc "Images one account may fetch a minute."
  def files_per_minute, do: 120

  # ---------- The list ----------

  @doc """
  A page of the list and the cursor of the next (nil: the last page). With
  `pin?` (every owner, the agent), every thread with a card waiting for an
  owner comes first on the first page, archived or not, and on no other
  page; the rest are the threads not archived, newest activity first. A
  page is a keyset on (activity, id), so threads made by the hundred never
  push an older one out of reach: it is a page further.
  """
  def list_page(reader, pin?, before, opts \\ [])

  def list_page(reader, pin?, before, []) do
    pinned_page(reader, pin?, before, &@store.threads(&1, &2, &3))
  end

  def list_page(reader, pin?, before, opts) do
    pinned_page(reader, pin?, before, &@store.threads(&1, &2, &3, opts))
  end

  # The first page: the reader's own pins first (docs/workshop.md, "Pins":
  # within them, the ones whose card waits for an owner lead, then the
  # rest by activity), then the other threads whose card waits for an
  # owner (`pin?`), then the rest. The waiting cards are one block on the
  # first page only and never on a keyset page; a pin counts only inside
  # the list's filter (`archived?`: archived threads are in this view).
  defp pinned_page(reader, pin?, before, fetch, archived? \\ false) do
    waiting = if pin?, do: @store.pending_threads(reader), else: []
    page = fetch.(reader, before, list_page_size() + 1)
    more? = length(page) > list_page_size()
    page = Enum.take(page, list_page_size())
    next = next_cursor(more?, page)
    waiting_ids = Enum.map(waiting, & &1.thread.id)
    rest = Enum.reject(page, &(&1.thread.id in waiting_ids))

    shown =
      if before == nil do
        {mine, others} =
          Enum.split_with(
            waiting,
            &(&1[:pinned] == true and (archived? or not &1.thread.archived))
          )

        {pins, unpinned} = Enum.split_with(rest, &(&1[:pinned] == true))
        mine ++ pins ++ Enum.map(others, &unpinned_here/1) ++ unpinned
      else
        rest
      end

    {shown, next}
  end

  # A waiting card's thread pinned but outside the filter (archived, while
  # archived threads are not shown) does not wear its pin here.
  defp unpinned_here(%{pinned: true} = listed), do: %{listed | pinned: false}
  defp unpinned_here(listed), do: listed

  defp next_cursor(true, [_ | _] = page) do
    last = List.last(page)

    case last[:pinned] do
      nil -> {last.order_us, last.thread.id}
      pinned -> {if(pinned, do: 1, else: 0), last.order_us, last.thread.id}
    end
  end

  defp next_cursor(_, _), do: nil

  @doc """
  A page cursor on the wire: `<order_us>_<id>` (the agent's), or
  `<pinned 0|1>_<order_us>_<id>` (a person's, whose pins lead).
  """
  def cursor_to_string({us, id}), do: "#{us}_#{id}"
  def cursor_to_string({p, us, id}), do: "#{p}_#{us}_#{id}"

  @doc "A cursor from the wire; anything else is the first page (nil)."
  def parse_cursor(raw) when is_binary(raw) do
    case Workshop.Text.split(raw, "_") do
      [us, id] ->
        with {:ok, us} <- Rules.parse_bounded(us),
             {:ok, id} when id > 0 <- Rules.parse_bounded(id) do
          {us, id}
        else
          _ -> nil
        end

      [p, us, id] when p in ["0", "1"] ->
        with {:ok, us} <- Rules.parse_bounded(us),
             {:ok, id} when id > 0 <- Rules.parse_bounded(id) do
          {String.to_integer(p), us, id}
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def parse_cursor(_), do: nil

  defp more_json(nil), do: nil
  defp more_json(cursor), do: cursor_to_string(cursor)

  @doc """
  `GET /?before=`: `{role, me, shortcuts, threads, more, people}`, a page
  of the list (`list_page/3`); `more` is the next page's cursor or null;
  `people` the role-holders a message may tag (`[{id, name}]`). Every
  owner's first page leads with the threads whose card waits for an owner
  (`needs_you`).
  """
  def threads_json(reader, before, now_ms) do
    with {:ok, {user_id, role}} <- Rules.enter(reader) do
      owner? = role == "owner"
      {shown, next} = list_page(user_id, owner?, parse_cursor(before))

      {:ok,
       ok([
         {"role", role},
         {"me", user_id},
         {"shortcuts", shortcuts_json(role)},
         {"threads", listed(shown, now_ms, owner?)},
         {"more", more_json(next)},
         {"people", people_json()},
         skills_count()
       ])}
    end
  end

  @doc """
  `GET /?archived=1&before=`: the same shape, of the archived threads only
  (`archived: true`), newest activity first. No pins: a card waiting in an
  archived thread is pinned on the open list's first page (and wears
  `needs_you` here too).
  """
  def archived_json(reader, before, now_ms) do
    with {:ok, {user_id, role}} <- Rules.enter(reader) do
      owner? = role == "owner"
      page = @store.threads(user_id, parse_cursor(before), list_page_size() + 1, archived: true)
      more? = length(page) > list_page_size()
      page = Enum.take(page, list_page_size())

      {:ok,
       ok([
         {"role", role},
         {"me", user_id},
         {"shortcuts", shortcuts_json(role)},
         {"archived", true},
         {"threads", listed(page, now_ms, owner?)},
         {"more", more_json(next_cursor(more?, page))},
         {"people", people_json()},
         skills_count()
       ])}
    end
  end

  @doc """
  `GET /?archived=all&before=`: the list with "Show archived" on, the same
  shape: the open threads and the archived ones together in one keyset
  page, newest activity first (each wears its `archived`), and the
  owners' pins first on the first page exactly as on the open list.
  """
  def all_json(reader, before, now_ms) do
    with {:ok, {user_id, role}} <- Rules.enter(reader) do
      owner? = role == "owner"

      {shown, next} =
        pinned_page(
          user_id,
          owner?,
          parse_cursor(before),
          fn r, b, l -> @store.threads(r, b, l, archived: :all) end,
          true
        )

      {:ok,
       ok([
         {"role", role},
         {"me", user_id},
         {"shortcuts", shortcuts_json(role)},
         {"archived", "all"},
         {"threads", listed(shown, now_ms, owner?)},
         {"more", more_json(next)},
         {"people", people_json()},
         skills_count()
       ])}
    end
  end

  defp parse_id(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, id} when id > 0 -> {:ok, id}
      _ -> {:error, Rules.not_found()}
    end
  end

  defp find_thread(raw) do
    with {:ok, id} <- parse_id(raw) do
      case @store.thread(id) do
        nil -> {:error, Rules.not_found()}
        thread -> {:ok, thread}
      end
    end
  end

  @doc """
  `GET /threads/:id?before=`: `{role, me, thread, shortcuts, messages,
  more, people, reactions}`, the newest page (or the page before message
  `before`), oldest first. `people` (`[{id, name}]`) are the role-holders a
  message may tag; `reactions` the set a person may leave
  (`[{reaction, glyph, label}]`).
  """
  def thread_json(reader, raw_id, before, now_ms) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         {:ok, thread} <- find_thread(raw_id) do
      before =
        case before && Rules.parse_bounded(before) do
          {:ok, n} -> n
          _ -> 0
        end

      page = @store.messages(thread.id, before, page_size() + 1)
      more? = length(page) > page_size()
      page = if more?, do: Enum.drop(page, 1), else: page

      # The quiet doc lines the page's span covers (docs/workshop.md, "Docs
      # in the chat"): those after its first message (from the thread's
      # start when it has no older page) and before the next page's first
      # (to the end on the newest page).
      events =
        Workshop.Docs.Links.events(
          thread.id,
          if(more? and page != [], do: hd(page).id, else: 0),
          if(before > 0, do: before, else: nil)
        )

      {:ok,
       ok([
         {"role", role},
         {"me", user_id},
         {"thread",
          Wire.thread_json(thread, 0, now_ms, starter: may_move?(user_id, role, thread))},
         {"shortcuts", shortcuts_json(role)},
         {"messages", Enum.map(page, &Wire.message_json(&1, nil))},
         {"doc_events", Enum.map(events, &Wire.doc_event_json/1)},
         {"more", more?},
         {"people", people_json()},
         {"reactions", Wire.reaction_kinds_json()},
         {"pinned", @store.pinned?(user_id, thread.id)}
       ])}
    end
  end

  @doc "Whether the reader may move this thread between agents: its starter, or an owner."
  def may_move?(user_id, role, thread),
    do: role == "owner" or (thread.created_by != nil and thread.created_by == user_id)

  # How many library skills the page may show (`GET skills`).
  defp skills_count, do: {"skills", Workshop.Skills.Shown.count()}

  defp listed(rows, now_ms, owner?), do: Enum.map(rows, &Wire.listed_json(&1, now_ms, owner?))

  defp people_json do
    Enum.map(@store.role_holders(), fn {id, name} -> object([{"id", id}, {"name", name}]) end)
  end

  @doc "The composer's chips for a role: `[{label, action}]`, `action` `send` or `attach`."
  def shortcuts_json(role) do
    Enum.map(Rules.shortcuts(role), fn
      {:send, words} -> object([{"label", words}, {"action", "send"}])
      {:attach, label} -> object([{"label", label}, {"action", "attach"}])
    end)
  end

  # ---------- Images ----------

  @doc """
  The files' sizes, before a byte of them is read: at most four, each at
  most 6 MB, 24 MB together.
  """
  def check_sizes(sizes),
    do: check_sizes_up_to(sizes, Rules.max_images(), too_many_images_message())

  @doc "`check_sizes/1` with another count (the agent's ten) and its sentence; every byte cap the same."
  def check_sizes_up_to(sizes, most, too_many) do
    cond do
      length(sizes) > most -> {:error, too_many}
      Enum.any?(sizes, &(&1 > Rules.max_image_bytes())) -> {:error, big_image_message()}
      Enum.sum(sizes) > Rules.max_message_image_bytes() -> {:error, heavy_message_message()}
      true -> :ok
    end
  end

  @doc "`check_sizes/1` for the controller, as the API's error."
  def sizes_json(sizes) do
    case check_sizes(sizes) do
      :ok -> :ok
      {:error, sentence} -> {:error, invalid(sentence)}
    end
  end

  @doc """
  Check every file: at most four, each at most 6 MB (24 MB together), each
  a PNG, JPEG, WebP or GIF by its bytes. Refused whole. `{:ok, uploads}`
  with `%{content_type, width, height, bytes}` each.
  """
  def check_images(files),
    do: check_images_up_to(files, Rules.max_images(), too_many_images_message())

  @doc "`check_images/1` with another count (the agent's ten) and its sentence."
  def check_images_up_to(files, most, too_many) do
    with :ok <- check_sizes_up_to(Enum.map(files, &byte_size/1), most, too_many) do
      Enum.reduce_while(files, {:ok, []}, fn bytes, {:ok, acc} ->
        case Image.sniff(bytes) do
          {:ok, s} -> {:cont, {:ok, [Map.put(s, :bytes, bytes) | acc]}}
          :error -> {:halt, {:error, not_an_image_message()}}
        end
      end)
      |> case do
        {:ok, uploads} -> {:ok, Enum.reverse(uploads)}
        error -> error
      end
    end
  end

  @doc "The bytes a message's images take."
  def upload_bytes(uploads), do: Enum.reduce(uploads, 0, &(&2 + byte_size(&1.bytes)))

  # ---------- Budgets ----------

  @doc "The account's minute and hour of posts."
  def buckets(user_id) do
    [
      {"workshop:" <> user_id <> ":minute", per_minute(), 60},
      {"workshop:" <> user_id <> ":hour", per_hour(), 3600}
    ]
  end

  @doc "A refusal from the limiter as the API's error."
  def limited({:refused, _key, retry_after_s}),
    do: {:limited, "rate_limited", limited_message(), max(retry_after_s, 1)}

  defp allow(buckets) do
    case Workshop.Limiter.allow(buckets) do
      :ok -> :ok
      refused -> {:error, limited(refused)}
    end
  end

  @doc "Spend one of the account's minute of acts (`:ok`, or the 429 to answer)."
  def acting(user_id),
    do: allow([{"workshop_act:" <> user_id <> ":minute", acts_per_minute(), 60}])

  @doc "Spend one of a writer's minute of doc tag writes (people and agents)."
  def tagging(key),
    do:
      allow([
        {"workshop_doc_tag:" <> key <> ":minute", Workshop.Docs.tag_writes_per_minute(), 60}
      ])

  @doc "A day's or the store's budget spent: the sentence, an hour to wait."
  def over_budget(sentence), do: {:limited, "workshop_budget", sentence, 3600}

  # Rename and archive: the thread's maker or an owner; anyone else is
  # told it is not there.
  defp manage(reader, raw_id) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         {:ok, thread} <- find_thread(raw_id) do
      if Rules.may_manage?(user_id, role, thread.created_by),
        do: {:ok, thread},
        else: {:error, Rules.not_found()}
    end
  end

  @doc """
  The optimistic id a client sends with a message, echoed on its copy: a
  ref (`Workshop.Rules.check_ref/1`) of at most 40 bytes, else nil.
  """
  def clean_client_ref(ref) when is_binary(ref) do
    case Rules.check_ref(ref) do
      {:ok, r} when r != "" and byte_size(r) <= 40 -> r
      _ -> nil
    end
  end

  def clean_client_ref(_), do: nil

  # ---------- Posting ----------

  @doc """
  `POST /threads/:id/forms/:form_id/answer {answers}`: a person's answers
  to an agent's open form (docs/workshop.md, "Questions in the chat"), once
  a form: any role-holder, one act of their minute; a person's text message
  carries them (its words a summary), so the agent's `wait` hears them
  with this person's role and id. 409 `closed` once answered or
  withdrawn. `{message, answer}`: the form's message as it now reads, and
  the answering message.
  """
  def answer_form_json(reader, raw_thread, raw_form, body) do
    with {:ok, {user_id, _role}} <- Rules.enter(reader),
         {:ok, thread} <- find_thread(raw_thread),
         {:ok, form_id} <- parse_id(raw_form),
         %{} = form <- Workshop.Forms.get(form_id) || {:error, Rules.not_found()},
         true <- form.thread_id == thread.id || {:error, Rules.not_found()},
         :ok <- acting(user_id),
         {:ok, answers} <- validated(Workshop.Forms.check_answers(form, (body || %{})["answers"])) do
      draft = %{
        thread_id: thread.id,
        user_id: user_id,
        kind: "text",
        body: Workshop.Forms.answer_words(form, answers),
        replies: [],
        card: nil,
        answer_of: nil,
        uploads: [],
        tags: []
      }

      post = fn -> @store.post_budgeted(draft, &Rules.budget(&1, 0)) end

      case Workshop.Forms.record_answer(form.id, answers, post) do
        {:ok, _form, said} ->
          said = @store.message(said.id) || said
          asked = @store.message(form.message_id)
          @store.mark_read(user_id, thread.id, said.id)
          announce_message(thread, said, nil)

          if asked,
            do: @store.announce({:thread, thread.id, "card", Wire.message_json(asked, nil)})

          @store.announce(:inbox)

          {:ok,
           ok([
             {"message", asked && Wire.message_json(asked, nil)},
             {"answer", Wire.message_json(said, nil)}
           ])}

        {:error, :closed} ->
          {:error, {:conflict, "closed", "These questions are answered or withdrawn already."}}

        {:error, :not_found} ->
          {:error, Rules.not_found()}

        {:error, sentence} when is_binary(sentence) ->
          {:error, over_budget(sentence)}
      end
    end
  end

  @doc """
  `POST /threads` (`thread` nil: a new thread, titled `title` or from the
  words) and `POST /threads/:id/messages`: `{message, thread}`. The words
  (may be empty with an image), up to four images (`files`: their bytes),
  by the session's account.

  A message that tags a role-holder (`Workshop.Rules.tags/2`, against the
  role-holders now) is an aside: stored with whom it tags, shown to
  people, and never the agent's (no inbox wake-up; the agent's reads leave
  it out). A new thread whose first message is an aside, given no title,
  is titled `Workshop.Rules.aside_title/0`, never from its words.

  A new thread's owner is decided in one place,
  `Workshop.Agents.route_for/3`: the writer's routing choice (`auto`,
  `mine`, `main`) over their active builder and whether it is online.
  """
  def post_json(reader, thread, text, title, client_ref, files, now_ms) do
    with {:ok, {user_id, role}} <- Rules.enter(reader),
         {:ok, existing} <- existing_thread(thread),
         # The cheap refusals first: the minute's and hour's posts are spent
         # before any image is looked at.
         :ok <- allow(buckets(user_id)),
         :ok <- validated(check_sizes(Enum.map(files, &byte_size/1))),
         {:ok, uploads} <- validated(check_images(files)),
         {:ok, text} <- validated(Rules.check_text(text, uploads != [])),
         bytes = upload_bytes(uploads),
         # A first look, so a refused post makes no empty thread; the real
         # check is the write's own, under the account's lock.
         :ok <- budgeted(Rules.budget(@store.usage(user_id), bytes)) do
      tags = Rules.tags(text, @store.role_holders())
      aside? = tags != []

      # A title the person typed names the thread (the agent will not
      # rename it); one made from the words is a default.
      named = title && Rules.check_title(title)

      title_for =
        named || if(aside?, do: Rules.aside_title(), else: Rules.title_from(text))

      named? = named != nil

      # The builder chosen was revoked before the row was written: the
      # thread is the deployer's, and the person's words are never lost.
      thread =
        existing ||
          @store.create_thread(
            title_for,
            user_id,
            named?,
            Workshop.Agents.route_for(user_id, now_ms, @store)
          ) ||
          @store.create_thread(title_for, user_id, named?, nil)

      draft = %{
        thread_id: thread.id,
        user_id: user_id,
        kind: "text",
        body: text,
        replies: [],
        card: nil,
        answer_of: nil,
        uploads: uploads,
        tags: tags
      }

      case @store.post_budgeted(draft, &Rules.budget(&1, bytes)) do
        {:ok, message} ->
          client_ref = clean_client_ref(client_ref)
          @store.mark_read(user_id, thread.id, message.id)
          announce_message(thread, message, client_ref)
          # An aside never wakes the agent: it is not the agent's to read.
          if not aside?, do: @store.announce(:inbox)
          thread = @store.thread(thread.id) || thread

          {:ok,
           ok([
             {"message", Wire.message_json(message, client_ref)},
             {"thread",
              Wire.thread_json(thread, 0, now_ms, starter: may_move?(user_id, role, thread))}
           ])}

        {:error, sentence} ->
          {:error, over_budget(sentence)}
      end
    end
  end

  defp existing_thread(nil), do: {:ok, nil}
  defp existing_thread(raw), do: find_thread(raw)

  defp validated(:ok), do: :ok
  defp validated({:ok, value}), do: {:ok, value}
  defp validated({:error, sentence}), do: {:error, invalid(sentence)}

  defp budgeted(:ok), do: :ok
  defp budgeted({:error, sentence}), do: {:error, over_budget(sentence)}

  @doc """
  A new message, said on its thread's channel and on every role-holder's
  lobby (`{thread_id, title, message_id, at_ms, kind, author_id, preview}`:
  enough for a list to count it unread and order itself).
  """
  def announce_message(thread, message, client_ref) do
    @store.announce({:thread, thread.id, "message", Wire.message_json(message, client_ref)})

    preview =
      case Wire.preview_of(message) do
        nil -> nil
        p -> Wire.preview_json(p)
      end

    @store.announce(
      {:lobby,
       object([
         {"thread_id", thread.id},
         {"title", thread.title},
         {"message_id", message.id},
         {"at_ms", message.inserted_ms},
         {"kind", message.kind},
         {"author_id", author_id(message.author)},
         {"preview", preview}
       ])}
    )

    # Every message is written through here: whose bell it rings, and so
    # whose Telegram, is the bell's to say.
    Workshop.Bell.rang({:message, message})
  end

  defp author_id(:agent), do: nil
  defp author_id(%{user_id: id}), do: id

  # ---------- Acts ----------

  @doc "`POST /threads/:id/title {title}`: `{thread}`. `body` is the decoded JSON body."
  def rename_json(reader, raw_id, body, now_ms) do
    with {:ok, thread} <- manage(reader, raw_id),
         {:ok, title} <- field(body, "title", &is_binary/1),
         title when is_binary(title) <-
           Rules.check_title(title) || {:error, invalid(Rules.title_refusal(title))},
         :ok <- renamed(@store.rename_thread(thread.id, title)) do
      thread = %{thread | title: title}
      @store.announce({:thread, thread.id, "thread", Wire.thread_json(thread, 0, now_ms)})

      @store.announce(
        {:lobby, object([{"thread_id", thread.id}, {"title", title}, {"kind", "thread"}])}
      )

      {:ok, ok([{"thread", Wire.thread_json(thread, 0, now_ms)}])}
    end
  end

  # A thread whose name is computed for good (a correction thread) keeps it.
  defp renamed(:ok), do: :ok
  defp renamed(:fixed), do: {:error, invalid("This thread keeps its name.")}

  @doc """
  `POST /threads/:id/pin` and `/unpin` (`pin?`): the reader's own pin on a
  thread, on or off, idempotent (docs/workshop.md, "Pins"). Any
  role-holder, on any thread they can open; one act of their minute. Said
  only to the reader's own lobby channels (`pinned`, `{thread_id,
  pinned}`): nobody else's news, no unread, no bell. `{thread_id, pinned}`.
  """
  def pin_json(reader, raw_id, pin?) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         {:ok, thread} <- find_thread(raw_id) do
      @store.set_pin(user_id, thread.id, pin?)
      payload = [{"thread_id", thread.id}, {"pinned", pin?}]
      @store.announce({:reader, user_id, "pinned", object(payload)})
      {:ok, ok(payload)}
    end
  end

  @doc "`POST /threads/:id/archive`: out of the list for everyone (its address still opens it)."
  def archive_json(reader, raw_id) do
    with {:ok, thread} <- manage(reader, raw_id) do
      @store.archive_thread(thread.id)
      @store.announce({:lobby, object([{"thread_id", thread.id}, {"kind", "archived"}])})

      # An archived thread is no work in hand: its status (a queued one
      # would otherwise stay) goes, said as the agent's `idle` is.
      if thread.status do
        @store.set_status(thread.id, nil)
        cleared = object([{"thread_id", thread.id}, {"status", nil}, {"kind", "status"}])
        @store.announce({:thread, thread.id, "status", cleared})
        @store.announce({:lobby, cleared})
      end

      {:ok, ok([])}
    end
  end

  @doc """
  `POST /threads/:id/unarchive`: back into everyone's list. Who may is who
  may archive (the thread's maker or an owner). `{thread}`.
  """
  def unarchive_json(reader, raw_id, now_ms) do
    with {:ok, thread} <- manage(reader, raw_id) do
      @store.unarchive_thread(thread.id)
      @store.announce({:lobby, object([{"thread_id", thread.id}, {"kind", "unarchived"}])})
      {:ok, ok([{"thread", Wire.thread_json(%{thread | archived: false}, 0, now_ms)}])}
    end
  end

  @doc "`POST /threads/:id/read {message_id}`: the reader's mark moves forward (never back)."
  def read_json(reader, raw_id, body) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         {:ok, thread} <- find_thread(raw_id),
         {:ok, message_id} <- field(body, "message_id", &is_integer/1) do
      if message_id > 0 and message_id <= thread.last_message_id do
        @store.mark_read(user_id, thread.id, message_id)
        tell_read(user_id, [thread.id])
      end

      {:ok, ok([])}
    end
  end

  @doc """
  `POST /messages/:id/answer {answer}`: an owner (any of them) answers a
  pending card, `approve` or `decline`, once. A member, and anybody else,
  is answered 404; a card already answered (by this owner or another) is
  409, and a card the agent withdrew is 409 "That card was withdrawn.".
  The answer is stored with the answering owner's account, their role at
  that moment and the moment, and written as a row of its own (`answer`)
  so the agent's inbox reads it. `{card}`.
  """
  def answer_json(reader, raw_id, body) do
    with {:ok, user_id} <- Rules.enter_as_owner(reader),
         :ok <- acting(user_id),
         {:ok, id} <- parse_id(raw_id),
         {:ok, card_message} <- found(@store.message(id)),
         {:ok, card} <- a_card(card_message),
         {:ok, answer} <- field(body, "answer", &is_binary/1),
         {:ok, {state, words}} <- answer_state(answer),
         :ok <- refused_unless_pending(card.state),
         :ok <- write_answer(id, state, user_id) do
      answer_row =
        @store.post(%{
          thread_id: card_message.thread_id,
          user_id: user_id,
          kind: "answer",
          body: words,
          replies: [],
          card: nil,
          answer_of: id,
          uploads: []
        })

      @store.mark_read(user_id, card_message.thread_id, answer_row.id)
      answered = @store.message(id) || card_message

      @store.announce({:thread, card_message.thread_id, "card", Wire.message_json(answered, nil)})

      case @store.thread(card_message.thread_id) do
        nil -> :ok
        thread -> announce_message(thread, answer_row, nil)
      end

      @store.announce(:inbox)
      {:ok, ok([{"card", Wire.message_json(answered, nil)}])}
    end
  end

  @doc """
  `POST /messages/:id/react {reaction}`: the reader's reaction of that kind
  on the message, on, or off when it is already there (one of each kind
  per person per message). Any role-holder, on a text (a person's or the
  agent's) or a card; any other message, and a message that is not there,
  is 404; a kind outside `Workshop.Rules.reactions/0` is 422. One act.
  Everyone with the thread open hears `reactions` on its channel
  (`{message_id, reactions}`); nothing reaches the agent, the bell or an
  unread count. `{message_id, reactions}`.
  """
  def react_json(reader, raw_id, body) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         {:ok, id} <- parse_id(raw_id),
         {:ok, message} <- found(@store.message(id)),
         :ok <- reactable(message.kind),
         {:ok, reaction} <- field(body, "reaction", &is_binary/1),
         :ok <- known_reaction(reaction) do
      toggled = @store.toggle_reaction(id, user_id, reaction)
      now = @store.message(id) || message
      reactions = Wire.reactions_json(Map.get(now, :reactions, []))
      payload = [{"message_id", id}, {"reactions", reactions}]
      @store.announce({:thread, message.thread_id, "reactions", object(payload)})

      # The author's bell asks its count again (a reaction note, on or
      # gone), wherever they are: never for their own reaction, never on
      # the agent's words or a card.
      case {message.kind, message.author} do
        {"text", %{user_id: author}} when author != user_id ->
          @store.announce(
            {:reader, author, "note", object([{"thread_ids", [message.thread_id]}])}
          )

          if toggled == :added,
            do: Workshop.Bell.rang({:reaction, message.thread_id, author, user_id})

        _ ->
          :ok
      end

      {:ok, ok(payload)}
    end
  end

  defp reactable(kind) do
    if Rules.reactable?(kind), do: :ok, else: {:error, Rules.not_found()}
  end

  defp known_reaction(reaction) do
    if Rules.reaction?(reaction),
      do: :ok,
      else: {:error, invalid("That is not one of the reactions.")}
  end

  defp found(nil), do: {:error, Rules.not_found()}
  defp found(message), do: {:ok, message}

  defp a_card(%{kind: "approval", card: %{} = card}), do: {:ok, card}
  defp a_card(_), do: {:error, Rules.not_found()}

  defp answer_state("approve"), do: {:ok, {"approved", "Ship it"}}
  defp answer_state("decline"), do: {:ok, {"declined", "Not yet"}}
  defp answer_state(_), do: {:error, invalid("Approve or decline.")}

  defp write_answer(id, state, user_id) do
    if @store.answer(id, state, user_id) do
      :ok
    else
      # Lost a race: to the agent's withdrawal, to another answer (another
      # owner's tap), or to the answerer's own role being taken (the card
      # is still pending: for them it is not there, as for a member).
      case @store.message(id) do
        %{card: %{state: "withdrawn"}} -> refused_unless_pending("withdrawn")
        %{card: %{state: "pending"}} -> {:error, Rules.not_found()}
        _ -> {:error, {:conflict, "answered", answered_message()}}
      end
    end
  end

  # Only a pending card is answered: an answered one is "Already
  # answered." and a withdrawn one "That card was withdrawn." (409 both).
  defp refused_unless_pending("pending"), do: :ok

  defp refused_unless_pending("withdrawn"),
    do: {:error, {:conflict, "withdrawn", Rules.withdrawn_message()}}

  defp refused_unless_pending(_), do: {:error, {:conflict, "answered", answered_message()}}

  @doc """
  A field of a JSON body, of the type `ok?` accepts; anything else
  (missing, another type, a body that is not an object) is "That is not a
  request.".
  """
  def field(%{} = body, key, ok?) do
    case Map.fetch(body, key) do
      {:ok, value} -> if ok?.(value), do: {:ok, value}, else: not_a_request()
      :error -> not_a_request()
    end
  end

  def field(_body, _key, _ok?), do: not_a_request()

  defp not_a_request, do: {:error, invalid("That is not a request.")}

  # ---------- The bell ----------

  @doc "Entries a page of the bell holds."
  def bell_page_size, do: 20

  @doc "Entries one `POST /bell/read` may name."
  def bell_read_most, do: 50

  @doc """
  `GET /bell?before=`: the bell's entries for the reader (`Workshop.Bell`),
  newest first, twenty a page, each older than `before` (epoch ms; none:
  the newest), and how many threads have news: `{unread, items, more}`.
  An item is `{kind, subject, line, sub, path, latest_ms, unread, card}`.
  A `before` that is not a bounded whole number names nothing: no items.
  """
  def bell_json(reader, before) do
    with {:ok, _} <- Rules.enter(reader) do
      items =
        case before_ms(before) do
          {:ok, ms} -> Workshop.Bell.notes(reader, ms, bell_page_size() + 1)
          :error -> []
        end

      {:ok,
       ok([
         {"unread", Workshop.Bell.unread(reader)},
         {"items", items |> Enum.take(bell_page_size()) |> Enum.map(&bell_item_json/1)},
         {"more", length(items) > bell_page_size()}
       ])}
    end
  end

  defp before_ms(nil), do: {:ok, 0}
  defp before_ms(raw), do: Rules.parse_bounded(raw)

  defp bell_item_json(note) do
    object([
      {"kind", note.kind},
      {"subject", note.subject},
      {"note", note.note},
      {"line", note.line},
      {"excerpt", note.excerpt},
      {"sub", note.sub},
      {"path", note.path},
      {"latest_ms", note.latest_ms},
      {"unread", note.unread},
      {"card", note.card}
    ])
  end

  @doc """
  `POST /bell/read {items: [{subject, at_ms}]}`: each thread read up to
  its `at_ms` (the bell's own mark, `Workshop.Bell.mark/3`: what the
  panel showed, so news landing after it still rings). At most fifty; one
  act. The reader's other tabs hear `read` on the lobby. `{unread}`.
  """
  def bell_read_json(reader, body) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- acting(user_id),
         {:ok, items} <- field(body, "items", &(is_list(&1) and length(&1) <= bell_read_most())),
         {:ok, marks} <- bell_marks(items) do
      Enum.each(marks, fn {subject, at_ms} -> Workshop.Bell.mark(reader, subject, at_ms) end)

      ids =
        for {subject, _} <- marks, {:ok, id} <- [Rules.parse_bounded(subject)], uniq: true, do: id

      agents? =
        Enum.any?(marks, fn {subject, _} ->
          String.starts_with?(subject, "agent-")
        end)

      if ids != [] or agents?, do: tell_read(user_id, ids)
      {:ok, ok([{"unread", Workshop.Bell.unread(reader)}])}
    end
  end

  defp bell_marks(items) do
    marks =
      Enum.map(items, fn
        %{"subject" => subject, "at_ms" => at_ms} when is_binary(subject) and is_integer(at_ms) ->
          {subject, at_ms}

        _ ->
          nil
      end)

    if Enum.member?(marks, nil), do: not_a_request(), else: {:ok, marks}
  end

  # The reader's own lobby channels (every tab, every machine) hear that
  # these threads were read, so each bell asks its count again.
  defp tell_read(user_id, thread_ids),
    do: @store.announce({:reader, user_id, "read", object([{"thread_ids", thread_ids}])})

  # ---------- Files and uploads ----------

  @doc "`GET /files/:id`: an image, for a role-holder only. `{:ok, stored}` with its bytes."
  def file(reader, raw_id) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         {:ok, id} <- parse_id(raw_id),
         # Each answer is up to 6 MB read into memory: a minute's worth per
         # account.
         :ok <- allow([{"workshop_file:" <> user_id <> ":minute", files_per_minute(), 60}]) do
      case @store.image(id) do
        nil -> {:error, Rules.not_found()}
        stored -> {:ok, stored}
      end
    end
  end

  @doc """
  Before an upload's body is read: who is posting (a role-holder, else
  404) and one of their minute's uploads, so a flood of large bodies is
  refused before it costs memory. `{:ok, user_id}`.
  """
  def upload_admit(reader) do
    with {:ok, {user_id, _}} <- Rules.enter(reader),
         :ok <- allow([{"workshop_upload:" <> user_id <> ":minute", uploads_per_minute(), 60}]) do
      {:ok, user_id}
    end
  end

  @doc "The answer when this account (or this machine) already reads as many uploads as it may at once."
  def upload_busy, do: {:limited, "upload_busy", busy_message(), 2}

  @doc """
  Joining `workshop:lobby` or `workshop:<thread id>` on the socket: a
  role-holder only, and only a thread that exists. `{:ok, role}`.
  """
  def join(reader, topic) do
    with {:ok, {_, role}} <- Rules.enter(reader) do
      case topic do
        "lobby" ->
          {:ok, role}

        raw ->
          with {:ok, _} <- find_thread(raw), do: {:ok, role}
      end
    end
  end

  @doc "Distinct threads' titles, read once each (the agent's lines name them)."
  def titles(messages) do
    messages
    |> Enum.map(& &1.thread_id)
    |> Enum.uniq()
    |> Enum.flat_map(fn id ->
      case @store.thread(id) do
        nil -> []
        t -> [{id, t.title}]
      end
    end)
    |> Map.new()
  end
end
