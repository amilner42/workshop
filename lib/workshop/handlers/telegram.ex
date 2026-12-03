defmodule Workshop.Handlers.Telegram do
  @moduledoc """
  An owner's Telegram (docs/workshop.md, "Telegram"): the people's doors
  under `path`, behind the same door as every people's route
  (`Workshop.Rules.enter/1`: 404 for anyone without a role) and the
  host's forgery protection on every POST; for a member, too, every one
  answers as an unknown address does (Telegram is an owner's alone):

      GET  telegram             the panel: `{telegram}`
      POST telegram/token       {token}: the bot checked with Telegram (getMe), its token
                                sealed, a pairing code: `{telegram, code}`
      POST telegram/code        a fresh pairing code: `{telegram, code}`
      POST telegram/check       the bot's latest messages read for the code: `{telegram, found}`
      POST telegram/settings    {enabled, excerpt}: `{telegram}`
      POST telegram/remove      the token and the chat forgotten: `{telegram}`

  **The token is never answered.** After it is saved, no door, no
  broadcast and no log line carries it: the panel knows the bot's
  username and whether it is connected, nothing more. It is wrapped in a
  `Workshop.Telegram.Secret` the moment it is read from the body, so even
  a crash in here prints it redacted.

  Each act spends the owner's minute of acts and their minute of Telegram
  acts (`Workshop.Telegram.acts_per_minute/0`), since each may call
  Telegram, which answers within a few seconds or is told it failed.
  """

  import Workshop.Json, only: [object: 1, ok: 1, invalid: 1]

  alias Workshop.{Rules, Telegram}
  alias Workshop.Handlers.People
  alias Workshop.Telegram.{Secret, Vault}

  @store Application.compile_env(:workshop, :store, Workshop.Store)

  def bad_token_message,
    do:
      "That is not a bot token: paste the whole line BotFather gave you (digits, a colon, then letters)."

  def unknown_token_message, do: "Telegram does not know that token."
  def no_answer_message, do: "Telegram did not answer. Try again in a moment."

  def webhook_message,
    do:
      "This bot sends its messages to a webhook, so they cannot be read here. Use a bot of its own for this."

  def unreadable_message,
    do: "This bot's token can no longer be read here: connect it again."

  # ---------- Who may ----------

  defp owner(reader) do
    case Rules.enter(reader) do
      {:ok, {user_id, "owner"}} -> {:ok, user_id}
      {:ok, _} -> {:error, Rules.not_found()}
      error -> error
    end
  end

  defp acting(user_id) do
    case Workshop.Limiter.allow([
           {"workshop_act:" <> user_id <> ":minute", People.acts_per_minute(), 60},
           {"workshop_tg:" <> user_id <> ":minute", Telegram.acts_per_minute(), 60}
         ]) do
      :ok -> :ok
      refused -> {:error, People.limited(refused)}
    end
  end

  defp available do
    if Telegram.available?(),
      do: :ok,
      else: {:error, {:conflict, "unavailable", "Telegram is not set up on this server."}}
  end

  # ---------- The panel ----------

  @doc """
  The panel's facts: `{available, state, bot, enabled, excerpt, problem,
  code_expires_ms}`. `state` is `none` (no bot), `pairing` (a bot, no
  chat yet) or `connected`; `problem` is null, `refused` (Telegram
  refused the token or the chat: delivery turned itself off) or
  `unreadable` (the token can no longer be unsealed: connect again).
  Never the token, never the chat's id.
  """
  def status_json(user_id) do
    row = @store.telegram(user_id)

    {state, bot, enabled, excerpt, problem, expires} =
      case row do
        nil ->
          {"none", nil, false, false, nil, nil}

        r ->
          readable? = match?({:ok, _}, Vault.open(user_id, r.box))

          {if(r.chat_id, do: "connected", else: "pairing"), "@" <> r.bot, r.enabled, r.excerpt,
           if(readable?, do: r.problem, else: "unreadable"), r.code_expires_ms}
      end

    object([
      {"available", Telegram.available?()},
      {"state", state},
      {"bot", bot},
      {"enabled", enabled},
      {"excerpt", excerpt},
      {"problem", problem},
      {"code_expires_ms", expires}
    ])
  end

  @doc "`GET telegram`: `{telegram}`."
  def panel_json(reader) do
    with {:ok, user_id} <- owner(reader) do
      {:ok, ok([{"telegram", status_json(user_id)}])}
    end
  end

  # ---------- Connecting ----------

  @doc """
  `POST telegram/token {token}`: the token's shape checked before
  anything (it reaches a path only if it is digits, a colon and 30 to 64
  URL-safe characters), then Telegram asked who the bot is (`getMe`); a
  bot it knows is saved, its token sealed, any chat paired before
  forgotten, and a pairing code made. `{telegram, code}`: the code in
  this answer only (it is stored as its sha256).
  """
  def connect_json(reader, body) do
    with {:ok, user_id} <- owner(reader),
         :ok <- available(),
         :ok <- acting(user_id),
         {:ok, secret} <- token_of(body),
         {:ok, bot} <- who_is(secret),
         {:ok, box} <- sealed(user_id, secret) do
      {code, hash} = Telegram.new_code()

      # Written only while still an owner: a demotion during getMe wins.
      if @store.put_telegram_bot(user_id, box, bot, hash, Telegram.code_minutes()),
        do: {:ok, ok([{"telegram", status_json(user_id)}, {"code", code}])},
        else: {:error, Rules.not_found()}
    end
  end

  defp token_of(%{"token" => token}) when is_binary(token) do
    token = String.trim(token)

    if Telegram.token?(token),
      do: {:ok, Secret.new(token)},
      else: {:error, invalid(bad_token_message())}
  end

  defp token_of(_), do: {:error, invalid(bad_token_message())}

  defp who_is(secret) do
    case @store.telegram_call("getMe", secret, %{}) do
      {:ok, 200, %{"ok" => true, "result" => %{"is_bot" => true, "username" => name}}}
      when is_binary(name) ->
        if Regex.match?(~r/\A[A-Za-z0-9_]{3,64}\z/, name),
          do: {:ok, name},
          else: {:error, invalid(unknown_token_message())}

      {:ok, status, _} when status in [401, 404] ->
        {:error, invalid(unknown_token_message())}

      _ ->
        {:error, invalid(no_answer_message())}
    end
  end

  defp sealed(user_id, secret) do
    case Vault.seal(user_id, secret) do
      {:ok, box} -> {:ok, box}
      {:error, :no_key} -> available()
    end
  end

  @doc "`POST telegram/code`: a fresh pairing code for the bot (the one before stops counting). `{telegram, code}`."
  def code_json(reader) do
    with {:ok, user_id} <- owner(reader),
         :ok <- available(),
         :ok <- acting(user_id),
         %{} <- @store.telegram(user_id) || no_bot() do
      {code, hash} = Telegram.new_code()

      if @store.put_telegram_code(user_id, hash, Telegram.code_minutes()),
        do: {:ok, ok([{"telegram", status_json(user_id)}, {"code", code}])},
        else: {:error, Rules.not_found()}
    end
  end

  defp no_bot, do: {:error, {:conflict, "no_bot", "Connect a bot first."}}

  @doc """
  `POST telegram/check`: the bot's latest messages (`getUpdates`) read
  for the waiting code, in a private chat, from a person
  (`Workshop.Telegram.find_chat/2`); found, that chat is bound (once: the
  code goes with the binding) and a test message is sent there through
  the outbox. 409 with no code waiting or the code expired; found false
  while it has not arrived. `{telegram, found}`.
  """
  def check_json(reader) do
    with {:ok, user_id} <- owner(reader),
         :ok <- available(),
         :ok <- acting(user_id),
         %{} = row <- @store.telegram(user_id) || no_bot(),
         {:ok, hash} <- waiting_code(row),
         {:ok, secret} <- readable(user_id, row),
         {:ok, updates} <- updates(secret) do
      found =
        case Telegram.find_chat(updates, hash) do
          {:ok, chat_id} -> @store.bind_telegram(user_id, chat_id, hash)
          :none -> false
        end

      if found, do: @store.telegram_hello(user_id)
      {:ok, ok([{"telegram", status_json(user_id)}, {"found", found}])}
    end
  end

  defp waiting_code(%{code_hash: hash, code_expires_ms: expires}) when is_binary(hash) do
    if is_integer(expires) and expires > System.system_time(:millisecond),
      do: {:ok, hash},
      else: {:error, {:conflict, "code_expired", "That code has expired: make a new one."}}
  end

  defp waiting_code(_), do: {:error, {:conflict, "no_code", "Make a pairing code first."}}

  defp readable(user_id, row) do
    case Vault.open(user_id, row.box) do
      {:ok, secret} -> {:ok, secret}
      :error -> {:error, {:conflict, "unreadable", unreadable_message()}}
    end
  end

  defp updates(secret) do
    case @store.telegram_call("getUpdates", secret, %{
           offset: -Telegram.updates_read(),
           limit: Telegram.updates_read(),
           timeout: 0
         }) do
      {:ok, 200, %{"ok" => true, "result" => updates}} when is_list(updates) ->
        {:ok, updates}

      {:ok, 409, _} ->
        {:error, {:conflict, "webhook", webhook_message()}}

      {:ok, status, _} when status in [401, 403, 404] ->
        {:error, invalid(unknown_token_message())}

      _ ->
        {:error, invalid(no_answer_message())}
    end
  end

  # ---------- The switches ----------

  @doc """
  `POST telegram/settings {enabled, excerpt}` (both booleans): delivery on
  or off without forgetting the bot or the chat, and whether the bell's
  excerpt rides along. Turning delivery on again clears a problem.
  `{telegram}`.
  """
  def settings_json(reader, body) do
    with {:ok, user_id} <- owner(reader),
         :ok <- acting(user_id),
         {:ok, enabled} <- People.field(body, "enabled", &is_boolean/1),
         {:ok, excerpt} <- People.field(body, "excerpt", &is_boolean/1),
         true <- @store.set_telegram(user_id, enabled, excerpt) || no_bot() do
      {:ok, ok([{"telegram", status_json(user_id)}])}
    end
  end

  @doc "`POST telegram/remove`: the bot's token and chat deleted (nothing to remove is fine). `{telegram}`."
  def remove_json(reader) do
    with {:ok, user_id} <- owner(reader),
         :ok <- acting(user_id) do
      @store.delete_telegram(user_id)
      {:ok, ok([{"telegram", status_json(user_id)}])}
    end
  end
end
