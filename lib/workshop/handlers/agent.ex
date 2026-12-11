defmodule Workshop.Handlers.Agent do
  @moduledoc """
  The Workshop's doors for the agents (docs/workshop.md, "The API",
  "Agents"), under `<path>/agent`, behind a bearer token
  (`Workshop.Web.AgentDoor` asks `admit/4` first, which names the agent:
  the deployer, or a builder). Who may use each:

      GET  whoami                  either: the agent's name and kind
      GET  inbox?after=&wait=      either, its own lines only (long poll)
      POST messages                the deployer in any thread; a builder in its own (or a new one)
      PUT  status                  the deployer in any thread; a builder in its own
      POST threads/:id/title       {title}: the thread's default name, until a person names it;
                                   the deployer in any thread, a builder in its own
      GET  threads?before=         either: a page, cards waiting for an owner first
      GET  threads/:id?before=     either: a thread's messages, paged back
      GET  files/:id               the deployer, any; a builder, those in its own threads
      POST handover                a builder, in its own thread: its work to the deployer
      POST approvals               the deployer only: a card
      GET  approvals/:id           the deployer only: a card's facts (the only approval check)
      POST approvals/:id/spend     the deployer only: the approval is used, once
      POST approvals/:id/withdraw  the deployer only: a pending card taken back
      GET  releases, POST releases either reads; the deployer only writes (`Workshop.Handlers.Releases`)

  A builder at a door its kind may not use, or writing in a thread that
  is not its own, is told 403 with a sentence that says so (never 404: it
  is no stranger, and its token is good). Its kind is asked again here at
  every door, after the door's own check.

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
  alias Workshop.{Agents, Rules, Wire}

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

  @doc """
  The budget, by address first (a wrong token spends it too), then by the
  agent: the deployer's own minute (as before there were builders), each
  builder's its own.
  """
  def buckets(source, agent) do
    by_source = {"workshop_agent:" <> source <> ":minute", per_minute_source(), 60}

    case agent do
      %{kind: _} -> [by_source, agent_bucket(agent)]
      _ -> [by_source]
    end
  end

  defp agent_bucket(%{kind: "builder", id: id}),
    do: {"workshop_agent:builder:#{id}:minute", per_minute_token(), 60}

  defp agent_bucket(_deployer), do: {"workshop_agent:token:minute", per_minute_token(), 60}

  @doc """
  The door: who the token is, `{:ok, agent}` (`Workshop.Agents.deployer/0`,
  or an active builder's `%{kind: "builder", id, name, user_id}`). 404 for
  no configured token or a short one (the whole API is closed, every
  minted token with it), no header, a wrong token, a revoked one or one
  whose person holds no role (the agent API does not exist for them); 429
  past a minute's budget.

  The configured token is compared in constant time and costs nothing
  else. Any other token first spends from its address's minute, and only a
  token of a minted token's shape, with that minute not spent, is looked
  up (by its sha256, `Workshop.Agents.builder_for/3`): a stranger cannot
  make the door read the database faster than the address's budget. A
  wrong token is 404 whatever the budget (a 429 would say the API is on),
  and so is a builder past its address's minute; a builder within it, past
  its own minute, is 429.
  """
  def admit(configured, header, source, equal) do
    if configured in [nil, ""] do
      {:error, Rules.not_found()}
    else
      token = bearer(header)

      if authorized?(configured, token, equal) do
        deployer = Agents.deployer()
        spent(deployer, Workshop.Limiter.allow(buckets(source, deployer)))
      else
        with :ok <- Workshop.Limiter.allow(buckets(source, nil)),
             true <- byte_size(configured) >= min_token(),
             %{} = builder <- Agents.builder_for(token, &@store.agent_by_token_hash/1, equal) do
          spent(builder, Workshop.Limiter.allow([agent_bucket(builder)]))
        else
          _ -> {:error, Rules.not_found()}
        end
      end
    end
  end

  defp spent(agent, :ok), do: {:ok, agent}

  defp spent(_agent, {:refused, _, s}),
    do: {:error, {:limited, "rate_limited", "Slow down.", max(s, 1)}}

  @doc "A builder at a door only the deployer may use: 403, and what to do instead."
  def deployer_only_error,
    do:
      {:forbidden, "deployer_only",
       "Only the deploying agent may do that. A builder hands its work over (POST handover)."}

  @doc "The deployer at the handover door: 403."
  def builder_only_error,
    do: {:forbidden, "builder_only", "Only a building agent hands its work over."}

  @doc "A builder writing in a thread another agent owns: 403."
  def not_yours_error,
    do:
      {:forbidden, "not_your_thread",
       "That thread is another agent's: read it, but do not write in it."}

  @doc "`:ok` for the deployer; a builder is refused (403)."
  def deployer_only(%{kind: "deployer"}), do: :ok
  def deployer_only(_agent), do: {:error, deployer_only_error()}

  @doc "`:ok` for a builder; the deployer is refused (403)."
  def builder_only(%{kind: "builder"}), do: :ok
  def builder_only(_agent), do: {:error, builder_only_error()}

  @doc """
  Whether the agent may write in the thread: the deployer in any; a
  builder only in a thread it owns now (`thread.agent`, nil for the
  deployer's).
  """
  def owns(%{kind: "deployer"}, _thread), do: :ok

  def owns(%{kind: "builder", id: id}, thread) do
    case Map.get(thread, :agent) do
      %{id: ^id} -> :ok
      _ -> {:error, not_yours_error()}
    end
  end

  def owns(_agent, _thread), do: {:error, not_yours_error()}

  # A builder as a status names it: `%{id, name}`; nil for the deployer.
  defp builder_ref(%{kind: "builder", id: id, name: name}), do: %{id: id, name: name}
  defp builder_ref(_deployer), do: nil

  # A guarded write that found its builder revoked: it is nobody now.
  defp gone_is_nobody(:ok), do: :ok
  defp gone_is_nobody(:gone), do: {:error, Rules.not_found()}

  # What the store knows an agent by: nil is the deployer.
  defp store_id(%{kind: "builder", id: id}), do: id
  defp store_id(_deployer), do: nil

  @doc """
  `GET whoami`: `{agent: {id, name, kind}, works_for}` (`id` null and
  `works_for` null for the deployer; a builder's person's username).
  """
  def whoami_json(agent) do
    works_for =
      case agent do
        %{kind: "builder", user_id: user_id} -> @store.name(user_id)
        _ -> nil
      end

    {:ok,
     ok([
       {"agent", Wire.agent_json(agent)},
       {"works_for", works_for}
     ])}
  end

  defp parse_int(raw, fallback) do
    case raw && Rules.parse_bounded(raw) do
      {:ok, n} -> n
      _ -> fallback
    end
  end

  @doc """
  `GET inbox?after=&wait=`: `{messages, cursor, latest_id}`. The agent's
  own lines with an id after `after`, oldest first
  (`Workshop.Store.inbox/3`): for the deployer, people's messages in the
  threads it owns, every owner's card answer and every builder's handover;
  for a builder, people's messages in the threads it owns, nothing else.
  None yet and `wait` > 0 (up to 25 s): it listens for the next one and
  asks once more when it comes or the wait ends. `cursor` is the newest id
  returned (else `after`); `latest_id` the newest message of all, for a
  first cursor.
  """
  def inbox_json(agent, raw_after, wait) do
    # Its loop checked in: online for the window (written at most every
    # twenty seconds a node; `Workshop.Presence`).
    Workshop.Presence.seen(agent, &@store.put_seen/1)

    cursor0 = max(parse_int(raw_after, 0), 0)
    wait_s = parse_int(wait, 0) |> max(0) |> min(max_wait_s())
    if wait_s > 0, do: @store.subscribe_inbox()

    found =
      case {@store.inbox(cursor0, inbox_limit(), store_id(agent)), wait_s} do
        {[], w} when w > 0 ->
          @store.await_inbox(w * 1000)
          @store.inbox(cursor0, inbox_limit(), store_id(agent))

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

  # The thread a post goes to, asked before anything else is checked:
  # `thread_id`'s (one the agent may write in), or nil for a new one.
  defp existing_target(_agent, nil), do: {:ok, nil}

  defp existing_target(agent, id) do
    with {:ok, thread} <- find_thread(id),
         :ok <- owns(agent, thread),
         do: {:ok, thread}
  end

  # A new thread titled `title` (else from the words), made by nobody (an
  # agent) and owned by the agent that starts it.
  defp target(agent, nil, title, text) do
    @store.create_thread(
      (title && Rules.check_title(title)) || Rules.title_from(text),
      nil,
      false,
      store_id(agent)
    )
  end

  defp target(_agent, thread, _title, _text), do: thread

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
      {:error, {:invalid, _, _} = e} -> {:error, e}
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
  words may be empty only with an image. The deployer writes in any
  thread; a builder only in a thread it owns (403 otherwise), and a new
  thread (`title`) is owned by the agent that starts it. (`cites`, from
  before 0.10.0, is ignored.)
  """
  def post_json(agent, body, files, now_ms) do
    grid? = is_map(body) and Map.get(body, "grid") not in [nil, ""]

    with {:ok, {thread_id, title, text, replies, kind}} <- decode_post(body),
         {:ok, existing} <- existing_target(agent, thread_id),
         {:ok, kind} <- post_kind(kind),
         {:ok, uploads} <- checked_images(files, grid?),
         {:ok, grid} <- grid_of(body, length(files), grid?),
         {:ok, text} <- validated(Rules.check_text(text, uploads != [])),
         {:ok, replies} <- validated(Rules.check_replies(replies)),
         # A first look, so a refused post makes no empty thread; the real
         # check is the write's own, under the store's lock.
         :ok <- store_room(uploads),
         %{} = thread <- target(agent, existing, title, text) || {:error, Rules.not_found()},
         {:ok, message} <-
           posted(grid, fn ->
             post_in_store(%{
               thread_id: thread.id,
               user_id: nil,
               kind: kind,
               body: text,
               replies: replies,
               card: nil,
               answer_of: nil,
               uploads: uploads,
               agent_id: store_id(agent)
             })
           end) do
      message = if grid, do: @store.message(message.id) || message, else: message
      People.announce_message(thread, message, nil)
      thread = @store.agent_thread(thread.id) || thread
      line = message

      {:ok,
       ok([
         {"message", Wire.agent_message_json(line, thread.title)},
         {"thread", Wire.thread_json(thread, 0, now_ms)}
       ])}
    end
  end

  @doc """
  `POST forms {thread_id, intro?, questions}`: a form of 1 to 10 questions
  in a thread the agent may write in (the deployer any, a builder its own;
  403 otherwise), carried by a text message whose words are its
  plain-text copy (docs/workshop.md, "Questions in the chat"). At most
  `Workshop.Forms.max_open/0` open forms a thread (409 `forms_open`) and
  `Workshop.Forms.per_hour/0` forms an hour an agent (429). `{form_id,
  message}`.
  """
  def ask_json(agent, body) do
    with %{} <- body || {:error, invalid("That is not a request.")},
         {:ok, thread} <- find_thread(form_thread_id(body["thread_id"])),
         :ok <- owns(agent, thread),
         {:ok, form} <- validated(Workshop.Forms.check(body)),
         :ok <- form_rate(agent),
         {:ok, made, message} <-
           asked(
             Workshop.Forms.ask(thread.id, form, fn ->
               post_in_store(%{
                 thread_id: thread.id,
                 user_id: nil,
                 kind: "text",
                 body: Workshop.Forms.words(form),
                 replies: [],
                 card: nil,
                 answer_of: nil,
                 uploads: [],
                 agent_id: store_id(agent)
               })
             end)
           ) do
      message = @store.message(message.id) || message
      People.announce_message(thread, message, nil)

      {:ok,
       ok([
         {"form_id", made.id},
         {"message", Wire.agent_message_json(message, thread.title)}
       ])}
    end
  end

  defp form_thread_id(n) when is_integer(n), do: n
  defp form_thread_id(raw) when is_binary(raw), do: parse_int(raw, 0)
  defp form_thread_id(_), do: 0

  defp form_rate(agent) do
    if Workshop.Limiter.allow([
         {"workshop_forms:#{store_id(agent) || "deployer"}:hour", Workshop.Forms.per_hour(), 3600}
       ]) == :ok,
       do: :ok,
       else:
         {:error,
          {:limited, "forms_limited", "#{Workshop.Forms.per_hour()} forms an hour at most.", 3600}}
  end

  defp asked({:ok, made, message}), do: {:ok, made, message}

  defp asked({:error, :full}),
    do:
      {:error,
       {:conflict, "forms_open",
        "This thread has #{Workshop.Forms.max_open()} open forms: wait for an answer, or withdraw one."}}

  defp asked({:error, e}), do: {:error, e}

  @doc """
  `POST forms/:id/withdraw`: an open form taken back by the agent that may
  write in its thread; it reads "Withdrawn" for everyone. 409 `closed` once
  answered or withdrawn. `{form_id, state}`.
  """
  def withdraw_form_json(agent, raw_id) do
    with {:ok, id} <- bounded_or_404(raw_id),
         %{} = form <- Workshop.Forms.get(id) || {:error, Rules.not_found()},
         {:ok, thread} <- find_thread(form.thread_id),
         :ok <- owns(agent, thread) do
      case Workshop.Forms.withdraw(id) do
        :ok ->
          message = @store.message(form.message_id)

          if message,
            do: @store.announce({:thread, thread.id, "card", Wire.message_json(message, nil)})

          {:ok, ok([{"form_id", id}, {"state", "withdrawn"}])}

        {:error, :closed} ->
          {:error, {:conflict, "closed", "That form is answered or withdrawn already."}}
      end
    end
  end

  defp bounded_or_404(raw) do
    case bounded(raw) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, Rules.not_found()}
    end
  end

  # A grid's layout beside its images (docs/workshop.md, "Mock grids"),
  # checked before anything is written; nil for a message without one.
  defp grid_of(_body, _count, false), do: {:ok, nil}

  defp grid_of(body, count, true) do
    case Workshop.Grids.check(body["grid"], count) do
      {:ok, grid} -> {:ok, grid}
      {:error, sentence} -> {:error, invalid(sentence)}
    end
  end

  defp posted(nil, post), do: post.()
  defp posted(grid, post), do: Workshop.Grids.post(grid, post)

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
  def approval_json(agent, thread_id, title, body, ref, files) do
    with :ok <- deployer_only(agent),
         {:ok, thread} <- find_thread(parse_int(thread_id, 0)),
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
  defp checked_images(files, grid? \\ false) do
    with :ok <- sizes_json(Enum.map(files, &byte_size/1), grid?) do
      People.check_images_up_to(
        files,
        image_cap(grid?),
        image_cap_message(grid?)
      )
      |> validated()
    end
  end

  # A grid's message carries up to 24 images; any other, ten. The bytes
  # are the same either way: 6 MB each, 24 MB together.
  defp image_cap(true), do: Workshop.Grids.max_images()
  defp image_cap(false), do: Rules.max_agent_images()
  defp image_cap_message(true), do: "Up to #{Workshop.Grids.max_images()} images in a grid."
  defp image_cap_message(false), do: People.too_many_agent_images_message()

  @doc """
  The agent's files' sizes on disk, before a byte is read (the controller
  asks it): up to ten, each at most 6 MB, 24 MB together.
  """
  def sizes_json(sizes, grid? \\ false) do
    case People.check_sizes_up_to(
           sizes,
           image_cap(grid?),
           image_cap_message(grid?)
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
      # The builder was revoked (or its person lost the role) between the
      # door and the write: nothing written, and it is nobody now.
      {:error, :gone} -> {:error, Rules.not_found()}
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
  def card_json(agent, raw_id) do
    with :ok <- deployer_only(agent), do: card_facts(raw_id)
  end

  defp card_facts(raw_id) do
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
  `idle` clears it. The deployer in any thread; a builder only in its own
  (403 otherwise). `{status}`.
  """
  def status_json(agent, body, now_ms) do
    with {:ok, {thread_id, state, text}} <- decode_status(body),
         {:ok, thread} <- find_thread(thread_id),
         :ok <- owns(agent, thread),
         {:ok, status} <- validated(Rules.check_status(state, text, now_ms)),
         :ok <- gone_is_nobody(@store.set_status(thread.id, status, store_id(agent))) do
      # Which builder said it, as its messages name it (nil: the deployer).
      status = status && Map.put(status, :agent, builder_ref(agent))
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
  moves no unread count, no bell and no activity. The deployer in any
  thread; a builder only in a thread it owns (403 otherwise), by the same
  rule. `{thread}`.
  """
  def rename_json(agent, raw_id, body, now_ms) do
    with {:ok, thread} <- find_thread(parse_int(raw_id, 0)),
         :ok <- owns(agent, thread),
         {:ok, title} <- title_field(body),
         title when is_binary(title) <-
           Rules.check_title(title) || {:error, invalid(Rules.title_refusal(title))},
         :ok <- agent_rename(thread.id, title, store_id(agent)) do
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

  defp agent_rename(id, title, agent_id) do
    case @store.agent_rename_thread(id, title, agent_id) do
      :ok -> :ok
      :named -> {:error, {:conflict, "named", named_message()}}
      :gone -> {:error, Rules.not_found()}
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
  `more` is the next page's cursor or null. Either kind reads every
  thread an agent may read; each says which agent owns it (`agent`).
  """
  def threads_json(agent, before, now_ms) do
    deployer? = Agents.deployer?(agent)

    # A builder reads no approval facts: no pins (they would say a card
    # waits), no card state or pending flag, and no answer as a preview.
    {shown, next} =
      People.list_page(
        nil,
        deployer?,
        People.parse_cursor(before),
        if(deployer?, do: [], else: [no_cards: true])
      )

    {:ok,
     ok([
       {"threads", Enum.map(shown, &Wire.listed_json(&1, now_ms, false, card_facts: deployer?))},
       {"more", next && People.cursor_to_string(next)}
     ])}
  end

  @doc "`GET threads/:id?before=`: `{thread, messages, more}`, in the inbox's shape, oldest first, fifty a page."
  def thread_json(agent, raw_id, before, now_ms) do
    deployer? = Agents.deployer?(agent)

    with {:ok, thread} <- find_thread(parse_int(raw_id, 0)) do
      before = max(parse_int(before, 0), 0)

      # A builder reads no approval facts: an owner's answer is left out
      # (its words say the outcome), and a card is a plain line, its title
      # and body, with no approval object and no state.
      page =
        @store.messages(thread.id, before, People.page_size() + 1,
          agent: true,
          no_answers: not deployer?
        )

      more? = length(page) > People.page_size()
      page = if more?, do: Enum.drop(page, 1), else: page

      {:ok,
       ok([
         {"thread", Wire.thread_json(thread, 0, now_ms)},
         {"messages",
          Enum.map(page, &Wire.agent_message_json(&1, thread.title, card_facts: deployer?))},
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
  def spend_json(agent, raw_id) do
    with :ok <- deployer_only(agent),
         {:ok, id, message, card} <- a_card(raw_id) do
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
  def withdraw_json(agent, raw_id) do
    with :ok <- deployer_only(agent),
         {:ok, id, message, card} <- a_card(raw_id),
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

  @doc """
  `GET files/:id`: an image; never one an aside holds (404, as one not
  there). A builder reads only the images in the threads it owns (403
  otherwise); the deployer, any.
  """
  def file(agent, raw_id) do
    with {:ok, id} <- positive(raw_id),
         %{} = stored <- @store.image(id, agent: true) || {:error, Rules.not_found()},
         :ok <- file_thread_ok(agent, stored.thread_id) do
      {:ok, stored}
    end
  end

  defp positive(raw) do
    case Rules.parse_bounded(raw) do
      {:ok, id} when id > 0 -> {:ok, id}
      _ -> {:error, Rules.not_found()}
    end
  end

  defp file_thread_ok(%{kind: "deployer"}, _thread_id), do: :ok

  defp file_thread_ok(agent, thread_id) do
    with {:ok, thread} <- find_thread(thread_id), do: owns(agent, thread)
  end

  @doc """
  `POST handover {thread_id, ref, text}`: a builder hands the work of a
  thread it owns to the deployer (docs/agent.md): a line in the thread for
  people (`kind: handover`, the builder's name, the ref and the words) and
  one in the deployer's inbox. `ref` names the work (a pull request and its
  full head commit, say): 1 to 120 letters, digits or `-_.:/#@`. The thread
  stays the builder's. A handover is information, never an approval. The
  deployer is refused (403), and so is a builder in another's thread.
  `{message}`.
  """
  def handover_json(agent, body, now_ms) do
    with :ok <- builder_only(agent),
         {:ok, {thread_id, ref, text}} <- decode_handover(body),
         {:ok, thread} <- find_thread(thread_id),
         :ok <- owns(agent, thread),
         {:ok, ref} <- validated(Rules.check_handover_ref(ref)),
         {:ok, text} <- validated(Rules.check_text(text, false)),
         {:ok, message} <-
           post_in_store(%{
             thread_id: thread.id,
             user_id: nil,
             kind: "handover",
             body: text,
             replies: [],
             card: nil,
             answer_of: nil,
             uploads: [],
             agent_id: store_id(agent),
             handover_ref: ref
           }) do
      People.announce_message(thread, message, nil)
      # The deployer's inbox: the one line of a builder's a deployer hears.
      @store.announce(:inbox)
      thread = @store.agent_thread(thread.id) || thread

      {:ok,
       ok([
         {"message", Wire.agent_message_json(message, thread.title)},
         {"thread", Wire.thread_json(thread, 0, now_ms)}
       ])}
    end
  end

  defp decode_handover(%{"thread_id" => id, "ref" => ref, "text" => text})
       when is_integer(id) and is_binary(ref) and is_binary(text),
       do: {:ok, {id, ref, text}}

  defp decode_handover(_), do: {:error, invalid("A handover is {thread_id, ref, text}.")}
end
