defmodule Workshop.Web.TelegramTest do
  @moduledoc """
  An owner's Telegram (docs/workshop.md, "Telegram"), against Telegram's
  stand-in (test/support/test_telegram.ex: no test talks to the network):

  - the doors: an owner's alone (a member, an account with no role, a
    read-only view, a guest and both kinds of agent token are the unknown
    answer); forgery protection on the writes; a minute's budget;
  - connecting: the token's shape before anything, the bot asked who it
    is, the token sealed (never in a row in clear, never in an answer, a
    broadcast, a log or an inspect);
  - pairing: only the code, in a private chat, from a person, once, within
    15 minutes, compared in constant time; a hello sent once paired;
  - the fan-out: every bell-ringing write is one message for an owner
    whose delivery is on, none when off, none for anyone not an owner now;
    the words are the bell entry's (an excerpt only when asked), sent as
    plain text, the link from the configured origin;
  - the outbox: bounded, retried with backoff, `retry_after` honoured, a
    401 turning delivery off, and never in a request's way.
  """
  use Workshop.ConnCase, async: false

  import ExUnit.CaptureLog

  alias Workshop.{Agents, Bell, Store, Telegram, TestTelegram}
  alias Workshop.Telegram.{Outbox, Secret, Vault}

  @origin "https://app.example.test"
  @token "123456789:AAH-the_test_token_0123456789abcdefgh"

  setup do
    Application.put_env(:workshop, :public_origin, @origin)
    Application.put_env(:workshop, :encryption_secret, {TestTelegram, :secret, []})
    TestTelegram.reset()
    Outbox.reset()
    tuning = Application.get_env(:workshop, :telegram_tuning)

    on_exit(fn ->
      Outbox.await_idle()
      Outbox.reset()
      Application.delete_env(:workshop, :public_origin)
      Application.delete_env(:workshop, :encryption_secret)
      Application.put_env(:workshop, :telegram_tuning, tuning)
    end)

    :ok
  end

  defp as(user, method, path, body \\ %{}) do
    conn = signed_in(user)

    case method do
      :get -> get(conn, "/papi/workshop" <> path)
      :post -> post(conn, "/papi/workshop" <> path, body)
    end
  end

  defp ok!(user, method, path, body \\ %{}),
    do: as(user, method, path, body) |> json_response(200)

  defp unknown?(fun), do: match?({:unknown, 404}, unknown_answer(fun))

  defp private_message(chat_id, text, extra \\ %{}) do
    %{
      "update_id" => System.unique_integer([:positive]),
      "message" =>
        Map.merge(
          %{
            "message_id" => 1,
            "chat" => %{"id" => chat_id, "type" => "private"},
            "from" => %{"id" => chat_id, "is_bot" => false},
            "text" => text
          },
          extra
        )
    }
  end

  # An owner whose Telegram is connected and paired with chat 4242.
  defp paired!(owner, chat_id \\ 4242) do
    %{"code" => code} = ok!(owner, :post, "/telegram/token", %{"token" => @token})
    TestTelegram.put_updates([private_message(chat_id, code)])
    assert %{"found" => true} = ok!(owner, :post, "/telegram/check")
    Outbox.await_idle()
    TestTelegram.reset()
    :ok
  end

  defp sends do
    Outbox.await_idle()
    TestTelegram.sends()
  end

  defp agent_says(thread_id, text) do
    agent()
    |> post("/papi/workshop/agent/messages", %{"thread_id" => thread_id, "text" => text})
    |> json_response(200)
  end

  # ---------- The doors ----------

  @doors [
    {:get, "/telegram"},
    {:post, "/telegram/token"},
    {:post, "/telegram/code"},
    {:post, "/telegram/check"},
    {:post, "/telegram/settings"},
    {:post, "/telegram/remove"}
  ]

  test "every door is an owner's: anybody else is the unknown answer, or the 404 a member gets" do
    owner = account("owner")
    member = account("member")
    plain = account(nil)

    for {method, path} <- @doors do
      body = %{"token" => @token, "enabled" => true, "excerpt" => true}

      for conn <- [guest(), signed_in(plain), signed_in(owner, viewing: true)] do
        assert unknown?(fn ->
                 case method do
                   :get -> get(conn, "/papi/workshop" <> path)
                   :post -> post(conn, "/papi/workshop" <> path, body)
                 end
               end),
               "#{method} #{path}"
      end

      # A member holds a role, so the Workshop's door lets them in; this
      # door is not theirs: 404, as every door they may not use.
      assert json_response(as(member, method, path, body), 404)["error"]["code"] == "not_found"

      # An agent's token is no session, the deployer's or a builder's.
      {:ok, %{token: builder}} = Agents.mint(owner.name, true)

      for token <- [Workshop.Fixtures.token(), builder] do
        assert unknown?(fn ->
                 conn = agent(guest(), token)

                 case method do
                   :get -> get(conn, "/papi/workshop" <> path)
                   :post -> post(conn, "/papi/workshop" <> path, body)
                 end
               end)
      end

      Agents.revoke(owner.name, true)
    end

    # Nobody but the owner reached Telegram.
    assert TestTelegram.calls() == []
    assert %{"telegram" => %{"state" => "none"}} = ok!(owner, :get, "/telegram")
  end

  test "the writes need the page's CSRF token" do
    owner = account("owner")
    {conn, token} = page(owner)

    for {:post, path} <- @doors do
      assert conn |> post("/papi/workshop" <> path, %{}) |> json_response(403)
      assert conn |> post("/papi/workshop" <> path, %{"token" => @token}) |> json_response(403)
    end

    assert conn
           |> put_req_header("x-csrf-token", token)
           |> post("/papi/workshop/telegram/remove", %{})
           |> json_response(200)

    assert TestTelegram.calls() == []
  end

  test "each act spends a minute of Telegram acts" do
    owner = account("owner")

    for _ <- 1..Telegram.acts_per_minute(), do: ok!(owner, :post, "/telegram/remove")
    conn = as(owner, :post, "/telegram/remove")
    assert %{"code" => "rate_limited", "retry_after_s" => s} = json_response(conn, 429)["error"]
    assert s > 0
  end

  test "without a secret or a public origin Telegram is off, and says so" do
    owner = account("owner")
    Application.delete_env(:workshop, :encryption_secret)
    assert %{"telegram" => %{"available" => false}} = ok!(owner, :get, "/telegram")

    assert json_response(as(owner, :post, "/telegram/token", %{"token" => @token}), 409)["error"][
             "code"
           ] == "unavailable"

    Application.put_env(:workshop, :encryption_secret, {TestTelegram, :secret, []})

    for origin <- [
          "http://app.example.test",
          "https://app.example.test/path",
          "javascript:x",
          nil
        ] do
      Application.put_env(:workshop, :public_origin, origin)
      refute Telegram.available?(), inspect(origin)
    end

    Application.put_env(:workshop, :public_origin, "http://localhost:4000")
    assert Telegram.available?()
    assert TestTelegram.calls() == []
  end

  # ---------- Connecting, and the token ----------

  test "a token of the wrong shape never reaches Telegram" do
    owner = account("owner")

    for bad <- [
          "",
          "123",
          "abc:defghijklmnopqrstuvwxyz0123456789",
          "123456789:short",
          "123456789:AAH/../../evil0123456789abcdefghijk",
          "123456789:AAH the token 0123456789abcdefghijkl",
          "123456789:AAH?x=0123456789abcdefghijklmnopq",
          String.duplicate("1", 30) <> ":" <> String.duplicate("a", 40)
        ] do
      assert json_response(as(owner, :post, "/telegram/token", %{"token" => bad}), 422)["error"][
               "message"
             ] =~ "not a bot token"
    end

    assert json_response(as(owner, :post, "/telegram/token", %{"token" => 7}), 422)
    assert TestTelegram.calls() == []
  end

  test "an unknown token is refused; Telegram not answering is said" do
    owner = account("owner")
    TestTelegram.answer("getMe", fn _ -> {:ok, 401, %{"ok" => false}} end)

    assert json_response(as(owner, :post, "/telegram/token", %{"token" => @token}), 422)["error"][
             "message"
           ] == "Telegram does not know that token."

    TestTelegram.answer("getMe", fn _ -> {:error, :timeout} end)

    assert json_response(as(owner, :post, "/telegram/token", %{"token" => @token}), 422)["error"][
             "message"
           ] =~ "did not answer"

    assert Store.telegram(owner.id) == nil
  end

  test "connecting: the bot's name and a code, the token sealed and never answered, logged or inspected" do
    owner = account("owner")

    # As a browser sends it (a JSON body, read only past the Workshop's
    # door), with the host filtering no parameter by name: every log line
    # of the request at debug, Phoenix's and the queries'.
    filter = Application.get_env(:phoenix, :filter_parameters)
    Application.put_env(:phoenix, :filter_parameters, [])

    log =
      try do
        with_log_level(:debug, fn ->
          capture_log([level: :debug], fn ->
            conn =
              signed_in(owner)
              |> put_req_header("content-type", "application/json")
              |> post("/papi/workshop/telegram/token", Jason.encode!(%{"token" => @token}))

            body = json_response(conn, 200)
            send(self(), {:connected, conn.resp_body, body})
          end)
        end)
      after
        Application.put_env(:phoenix, :filter_parameters, filter)
      end

    assert_received {:connected, raw, body}
    refute raw =~ @token
    refute raw =~ "AAH-the_test_token"
    assert %{"telegram" => %{"state" => "pairing", "bot" => "@test_bot"}, "code" => code} = body
    assert code =~ ~r/\A[A-HJKMNP-Z2-9]{8}\z/
    refute log =~ "the_test_token"
    # The request's own log lines were captured (Phoenix's, the queries'):
    # none holds it.
    assert log =~ "PeopleController.telegram_token"
    assert log =~ "INSERT INTO workshop_telegram"

    # Telegram was asked with the token in hand, as a Secret.
    assert [{"getMe", %Secret{value: @token}, %{}}] = TestTelegram.calls()

    # The row holds it sealed, bound to the account.
    row = Store.telegram(owner.id)
    refute row.box =~ "the_test_token"
    assert {:ok, %Secret{value: @token}} = Vault.open(owner.id, row.box)
    assert Vault.open(account("owner").id, row.box) == :error
    refute inspect(row) =~ "the_test_token"
    refute inspect(Secret.new(@token)) =~ "the_test_token"
    assert row.code_hash == Telegram.hash_code(code)

    # Every door's answer after it: never the token.
    for {method, path, body} <- [
          {:get, "/telegram", %{}},
          {:post, "/telegram/code", %{}},
          {:post, "/telegram/check", %{}},
          {:post, "/telegram/settings", %{"enabled" => true, "excerpt" => true}},
          {:get, "/agents", %{}},
          {:get, "/bell", %{}},
          {:get, "", %{}}
        ] do
      conn = as(owner, method, path, body)
      refute conn.resp_body =~ "the_test_token", path
    end

    # Interpolating it raises, and the error is redacted.
    error =
      assert_raise Protocol.UndefinedError, fn ->
        apply(String.Chars, :to_string, [Secret.new(@token)])
      end

    refute Exception.message(error) =~ "the_test_token"
  end

  defp with_log_level(level, fun) do
    previous = Logger.level()
    Logger.configure(level: level)

    try do
      fun.()
    after
      Logger.configure(level: previous)
    end
  end

  test "the seal: a round trip, and another key, another account or a byte changed fail closed" do
    owner = account("owner")
    secret = Secret.new(@token)
    {:ok, box} = Vault.seal(owner.id, secret)
    assert {:ok, ^secret} = Vault.open(owner.id, box)
    {:ok, again} = Vault.seal(owner.id, secret)
    assert again != box

    <<v, iv::binary-12, tag::binary-16, ct::binary>> = box

    flipped =
      :binary.bin_to_list(ct) |> List.update_at(0, &Bitwise.bxor(&1, 1)) |> :binary.list_to_bin()

    assert Vault.open(owner.id, <<v, iv::binary, tag::binary, flipped::binary>>) == :error
    assert Vault.open(owner.id, "nonsense") == :error
    assert Vault.open(Ecto.UUID.generate(), box) == :error

    Application.put_env(:workshop, :encryption_secret, {String, :duplicate, ["another-key-", 4]})
    assert Vault.open(owner.id, box) == :error

    # The panel says so, and pairing cannot go on.
    Application.put_env(:workshop, :encryption_secret, {TestTelegram, :secret, []})
    ok!(owner, :post, "/telegram/token", %{"token" => @token})
    Application.put_env(:workshop, :encryption_secret, {String, :duplicate, ["another-key-", 4]})
    assert %{"telegram" => %{"problem" => "unreadable"}} = ok!(owner, :get, "/telegram")

    assert json_response(as(owner, :post, "/telegram/check"), 409)["error"]["code"] ==
             "unreadable"

    Application.delete_env(:workshop, :encryption_secret)
    assert Vault.seal(owner.id, secret) == {:error, :no_key}
  end

  test "the log guard redacts a bot token in an address: a string, or a report from the HTTP stack" do
    log =
      capture_log(fn ->
        require Logger
        Logger.error("crashed on ~c\"https://api.telegram.org/bot#{@token}/sendMessage\"")

        :logger.error(%{request: ~c"https://api.telegram.org/bot#{@token}/getMe"}, %{
          mfa: {:httpc_handler, :handle_info, 2}
        })
      end)

    refute log =~ "the_test_token"
    assert log =~ "bot[REDACTED]"
  end

  test "the log guard: a huge report from elsewhere passes at once, untouched; a hostile one never removes it" do
    alias Workshop.Telegram.Redact
    big = Map.new(1..200_000, &{&1, "value #{&1}"})

    event = %{
      level: :error,
      msg: {:report, big},
      meta: %{mfa: {:some_game_table, :handle_info, 2}}
    }

    # Budget: well under a millisecond (it is a few pattern matches; the
    # report is never formatted).
    {micros, passed} = :timer.tc(fn -> Redact.filter(event, []) end)
    assert passed == event
    assert micros < 1_000, "#{micros} µs"

    for how <- [:raise, :throw, :exit] do
      hostile = %{
        level: :error,
        msg: {:report, %{bad: %Workshop.TestHostile{how: how}}},
        meta: %{mfa: {:httpc_handler, :x, 1}}
      }

      assert Redact.filter(hostile, []) == hostile

      # Nothing escapes the filter, so :logger never removes it.
    end

    assert Enum.any?(:logger.get_primary_config().filters, fn {id, _} ->
             id == :workshop_telegram_redact
           end)
  end

  # ---------- Pairing ----------

  test "pairing: only the code binds, in a private chat, from a person, once" do
    owner = account("owner")
    %{"code" => code} = ok!(owner, :post, "/telegram/token", %{"token" => @token})

    # A stranger writing to the bot, a group, a channel post, another
    # bot, an edit, a wrong code: nothing binds.
    TestTelegram.put_updates([
      private_message(1, "hello"),
      private_message(2, "WRONGCOD"),
      private_message(3, code <> "x"),
      %{
        "update_id" => 1,
        "message" => %{"chat" => %{"id" => -5, "type" => "group"}, "text" => code}
      },
      %{
        "update_id" => 2,
        "message" => %{"chat" => %{"id" => -6, "type" => "supergroup"}, "text" => code}
      },
      %{
        "update_id" => 3,
        "channel_post" => %{"chat" => %{"id" => -7, "type" => "channel"}, "text" => code}
      },
      %{
        "update_id" => 4,
        "edited_message" => %{"chat" => %{"id" => 8, "type" => "private"}, "text" => code}
      },
      private_message(9, code, %{"from" => %{"id" => 9, "is_bot" => true}})
    ])

    assert %{"found" => false, "telegram" => %{"state" => "pairing"}} =
             ok!(owner, :post, "/telegram/check")

    assert [{"getUpdates", %Secret{value: @token}, %{offset: -100, limit: 100, timeout: 0}}] =
             TestTelegram.calls() |> Enum.filter(&(elem(&1, 0) == "getUpdates"))

    # The code from a private chat (lower case, or by the deep link's /start) binds that chat.
    TestTelegram.put_updates([
      private_message(1, "hello"),
      private_message(77, "/start " <> String.downcase(code))
    ])

    assert %{"found" => true, "telegram" => %{"state" => "connected", "enabled" => true}} =
             ok!(owner, :post, "/telegram/check")

    assert Store.telegram(owner.id).chat_id == 77
    assert Store.telegram(owner.id).code_hash == nil

    # The hello, to that chat.
    assert [%{chat_id: 77, text: "Connected: " <> _}] = sends()
    refute Map.has_key?(hd(TestTelegram.sends()), :parse_mode)

    # The same code again: none is waiting.
    TestTelegram.put_updates([private_message(99, code)])
    assert json_response(as(owner, :post, "/telegram/check"), 409)["error"]["code"] == "no_code"
    assert Store.telegram(owner.id).chat_id == 77

    # Binding itself is once per code, even for a racing second check.
    {_c, hash} = Telegram.new_code()
    Store.put_telegram_code(owner.id, hash, 15)
    assert Store.bind_telegram(owner.id, 5, hash)
    refute Store.bind_telegram(owner.id, 6, hash)
  end

  test "a code expires in 15 minutes; a fresh one replaces the last" do
    owner = account("owner")
    %{"code" => first} = ok!(owner, :post, "/telegram/token", %{"token" => @token})

    expires = ok!(owner, :get, "/telegram")["telegram"]["code_expires_ms"]
    assert_in_delta expires, System.system_time(:millisecond) + 15 * 60_000, 10_000

    %{"code" => second} = ok!(owner, :post, "/telegram/code")
    assert second != first

    TestTelegram.put_updates([private_message(5, first)])
    assert %{"found" => false} = ok!(owner, :post, "/telegram/check")

    Repo.query!(
      "UPDATE workshop_telegram SET code_expires_at = (now() AT TIME ZONE 'UTC') - interval '1 second'"
    )

    TestTelegram.put_updates([private_message(5, second)])

    assert json_response(as(owner, :post, "/telegram/check"), 409)["error"]["code"] ==
             "code_expired"

    refute Store.bind_telegram(owner.id, 5, Telegram.hash_code(second))
  end

  test "the code is compared by its digest in constant time" do
    {code, hash} = Telegram.new_code()
    assert Telegram.find_chat([private_message(1, code)], hash) == {:ok, 1}
    assert Telegram.find_chat([private_message(1, " " <> code <> "\n")], hash) == {:ok, 1}
    assert Telegram.find_chat([private_message(1, String.slice(code, 0, 7))], hash) == :none
    assert Telegram.find_chat([private_message(1, String.duplicate("A", 5000))], hash) == :none
    assert Telegram.find_chat([%{"message" => "x"}, 3, nil], hash) == :none

    source = File.read!(Path.expand("../../../lib/workshop/telegram.ex", __DIR__))
    assert source =~ "Plug.Crypto.secure_compare(hash_code(words), code_hash)"
  end

  test "a bot behind a webhook is told plainly" do
    owner = account("owner")
    ok!(owner, :post, "/telegram/token", %{"token" => @token})
    TestTelegram.answer("getUpdates", fn _ -> {:ok, 409, %{"ok" => false}} end)
    assert json_response(as(owner, :post, "/telegram/check"), 409)["error"]["code"] == "webhook"
  end

  # ---------- The fan-out ----------

  test "every bell-ringing write is one message for an owner with delivery on" do
    owner = account("owner")
    other_owner = account("owner")
    member = account("member")
    paired!(owner)
    thread = Store.create_thread("Louder", member.id)

    # The agent's text: every owner's bell.
    agent_says(thread.id, "Done: it is louder now")

    assert [%{chat_id: 4242, text: text}] = sends()
    assert text == "The agent wrote\nLouder\n#{@origin}/workshop/t/#{thread.id}"
    refute text =~ "louder now"

    # A card: that it waits, never its body.
    TestTelegram.reset()

    agent()
    |> post("/papi/workshop/agent/approvals", %{
      "thread_id" => thread.id,
      "title" => "Ship abc",
      "body" => "the secret plan",
      "ref" => "deploy-x"
    })
    |> json_response(200)

    assert [%{text: card}] = sends()
    assert card == "The agent asks to ship\nLouder\n#{@origin}/workshop/t/#{thread.id}"

    # An aside tagging the owner; one tagging only someone else rings nothing here.
    TestTelegram.reset()
    ok!(member, :post, "/threads/#{thread.id}/messages", %{"text" => "@#{other_owner.name} look"})
    assert sends() == []
    ok!(member, :post, "/threads/#{thread.id}/messages", %{"text" => "@#{owner.name} look"})
    assert [%{text: note}] = sends()
    assert note == "#{member.name} left you a note\nLouder\n#{@origin}/workshop/t/#{thread.id}"

    # A reaction on the owner's text; taking it back rings nothing; their own, nothing.
    TestTelegram.reset()
    mine = ok!(owner, :post, "/threads/#{thread.id}/messages", %{"text" => "mine"})["message"]
    assert sends() == []
    ok!(member, :post, "/messages/#{mine["id"]}/react", %{"reaction" => "up"})
    assert [%{text: reacted}] = sends()
    assert reacted =~ "#{member.name} reacted"
    TestTelegram.reset()
    ok!(member, :post, "/messages/#{mine["id"]}/react", %{"reaction" => "up"})
    ok!(owner, :post, "/messages/#{mine["id"]}/react", %{"reaction" => "up"})
    assert sends() == []

    # A person's plain text, a status line, an answer: no bell, nothing.
    ok!(member, :post, "/threads/#{thread.id}/messages", %{"text" => "plain"})

    agent()
    |> post("/papi/workshop/agent/messages", %{
      "thread_id" => thread.id,
      "text" => "x",
      "kind" => "status"
    })
    |> json_response(200)

    assert sends() == []

    # An agent event: another owner adds an agent.
    ok!(other_owner, :post, "/agents/mine")
    assert [%{text: event}] = sends()
    assert event == "#{other_owner.name} added an agent\nMy agent\n#{@origin}/workshop/agent"
  end

  test "a member's request and its reveal ring the owners too" do
    owner = account("owner")
    member = account("member")
    paired!(owner)

    ok!(member, :post, "/agents/requests")
    assert [%{text: asked}] = sends()
    assert String.starts_with?(asked, "#{member.name} asked for an agent\n")
    TestTelegram.reset()
    %{"request" => %{"id" => id}} = ok!(member, :get, "/agents")["me"]
    ok!(owner, :post, "/agents/requests/#{id}/approve")
    # The owner's own approval is not news for them.
    assert sends() == []
    ok!(member, :post, "/agents/reveal")
    assert [%{text: added}] = sends()
    assert String.starts_with?(added, "#{member.name} added an agent\n")
  end

  test "none when delivery is off, none for a member, none for a demoted owner (whose bot goes)" do
    owner = account("owner")
    paired!(owner)
    thread = Store.create_thread("T", owner.id)

    ok!(owner, :post, "/telegram/settings", %{"enabled" => false, "excerpt" => false})
    agent_says(thread.id, "one")
    assert sends() == []

    assert %{"telegram" => %{"state" => "connected", "enabled" => false}} =
             ok!(owner, :get, "/telegram")

    ok!(owner, :post, "/telegram/settings", %{"enabled" => true, "excerpt" => false})
    agent_says(thread.id, "two")
    assert length(sends()) == 1

    # A role changed outside the operator tasks: nothing is sent all the same.
    TestTelegram.reset()
    Repo.query!("UPDATE users SET workshop_role = 'member' WHERE id = $1::text::uuid", [owner.id])
    agent_says(thread.id, "three")
    assert sends() == []

    # Through them: the bot and its chat are deleted.
    Repo.query!("UPDATE users SET workshop_role = 'owner' WHERE id = $1::text::uuid", [owner.id])
    {:ok, _} = Workshop.Roles.grant(owner.name, "member", true)
    assert Store.telegram(owner.id) == nil
    assert json_response(as(owner, :get, "/telegram"), 404)

    # And an account deleted takes its row.
    other = account("owner")
    paired!(other)
    Repo.query!("DELETE FROM users WHERE id = $1::text::uuid", [other.id])
    assert Repo.query!("SELECT count(*) FROM workshop_telegram").rows == [[0]]
  end

  test "the excerpt switch adds the bell's excerpt; a title with markup is sent as plain, defanged words" do
    owner = account("owner")
    paired!(owner)
    title = "*bold* _it_ <b>x</b> [l](http://evil) `c`"
    thread = Store.create_thread(title, owner.id)

    ok!(owner, :post, "/telegram/settings", %{"enabled" => true, "excerpt" => true})
    agent_says(thread.id, "First line *here*\nsecond line")

    assert [%{text: text} = params] = sends()

    assert text ==
             "The agent wrote\n#{Telegram.defang(title)}\nFirst line *here*\n#{@origin}/workshop/t/#{thread.id}"

    assert Telegram.defang(title) == "*bold* _it_ <b>x<\u{FF0F}b> [l](http[:]/\u{FF0F}evil) `c`"

    refute text =~ "second line"
    refute Map.has_key?(params, :parse_mode)
    assert params.link_preview_options == %{is_disabled: true}
  end

  test "titles and excerpts carry no link, @name or /command: only the last line links" do
    owner = account("owner")
    paired!(owner)
    ok!(owner, :post, "/telegram/settings", %{"enabled" => true, "excerpt" => true})

    linky = [
      "Read https://evil.example.com/login now",
      "see t.me/evil_bot",
      "ask @admin_bot",
      "/start then /setcode 1",
      "visit xn--80ak6aa92e.com",
      "visit пример。рф or evil．com",
      "evil.com",
      "mail a@b.co",
      "tg://resolve?domain=evil"
    ]

    for words <- linky do
      TestTelegram.reset()
      thread = Store.create_thread(words, owner.id)
      agent_says(thread.id, words)
      assert [%{text: text}] = sends()
      [line, title, excerpt, link] = String.split(text, "\n")
      assert line == "The agent wrote"
      assert link == "#{@origin}/workshop/t/#{thread.id}"

      for shown <- [title, excerpt] do
        refute shown =~ ~r/[\p{L}\p{N}_-][.\x{3002}\x{FF0E}\x{FF61}][\p{L}\p{N}]/u,
               "#{words} -> #{shown}"

        refute shown =~ "://", shown
        refute shown =~ ~r/@\w/u, shown
        refute shown =~ ~r/(^|\s)\/\w/u, shown
      end
    end
  end

  test "a demotion while Telegram is asked wins: nothing is written" do
    owner = account("owner")

    TestTelegram.answer("getMe", fn _ ->
      Repo.query!("UPDATE users SET workshop_role = 'member' WHERE id = $1::text::uuid", [
        owner.id
      ])

      {:ok, 200, %{"ok" => true, "result" => %{"is_bot" => true, "username" => "test_bot"}}}
    end)

    assert json_response(as(owner, :post, "/telegram/token", %{"token" => @token}), 404)
    assert Store.telegram(owner.id) == nil

    # Pairing: demoted while getUpdates is read; the chat is not bound.
    other = account("owner")
    TestTelegram.reset()
    %{"code" => code} = ok!(other, :post, "/telegram/token", %{"token" => @token})

    TestTelegram.answer("getUpdates", fn _ ->
      Repo.query!("UPDATE users SET workshop_role = 'member' WHERE id = $1::text::uuid", [
        other.id
      ])

      {:ok, 200, %{"ok" => true, "result" => [private_message(9, code)]}}
    end)

    assert %{"found" => false} = ok!(other, :post, "/telegram/check")
    assert Store.telegram(other.id).chat_id == nil
    {_c, hash} = Telegram.new_code()
    refute Store.put_telegram_code(other.id, hash, 15)
    refute Store.set_telegram(other.id, true, true)
    refute Store.bind_telegram(other.id, 9, Store.telegram(other.id).code_hash)
  end

  test "taking a role works on a database not yet at v9 (the off-switch)" do
    owner = account("owner")
    # The table gone inside this test's transaction, as on a host that took
    # the library without its migration; rolled back after.
    Repo.query!("DROP TABLE workshop_telegram")
    assert {:ok, %{to: nil}} = Workshop.Roles.revoke(owner.name, true)
    assert Workshop.Store.role(owner.id) == nil
    member = account("member")
    assert {:ok, %{to: nil}} = Workshop.Roles.revoke(member.name, true)
  end

  test "the stored code is a keyed digest, not its sha256; codes are evenly drawn" do
    {code, hash} = Telegram.new_code()
    refute hash == :crypto.hash(:sha256, code)
    assert hash == Telegram.hash_code(code)
    Application.put_env(:workshop, :encryption_secret, {String, :duplicate, ["another-key-", 4]})
    refute Telegram.hash_code(code) == hash
    Application.put_env(:workshop, :encryption_secret, {TestTelegram, :secret, []})

    counts =
      Enum.reduce(1..2_000, %{}, fn _, acc ->
        {c, _} = Telegram.new_code()
        assert c =~ ~r/\A[A-HJKMNP-Z2-9]{8}\z/
        c |> String.graphemes() |> Enum.reduce(acc, &Map.update(&2, &1, 1, fn n -> n + 1 end))
      end)

    # 16,000 letters over 31: each about 516; none far off.
    assert map_size(counts) == 31
    assert Enum.all?(Map.values(counts), &(&1 in 380..660)), inspect(counts)
  end

  test "under a 429 storm the cap holds, counting what waits to be tried again" do
    Application.put_env(:workshop, :telegram_tuning,
      queue: 3,
      attempts: 4,
      backoff_ms: 5,
      max_wait_ms: 150,
      timeout_ms: 1_000
    )

    owner = account("owner")
    paired!(owner)

    TestTelegram.answer("sendMessage", fn _ ->
      {:ok, 429, %{"ok" => false, "parameters" => %{"retry_after" => 5}}}
    end)

    capture_log(fn ->
      for i <- 1..8, do: Outbox.push({:send, owner.id, "n#{i}", 1})

      for _ <- 1..30 do
        %{queued: q, waiting: w} = Outbox.stats()
        assert q + w <= 3, "#{q} queued, #{w} waiting"
        Process.sleep(10)
      end

      assert Outbox.await_idle(10_000) == :ok
    end)

    assert Outbox.stats().dropped >= 5
  end

  test "what is read already, or archived, is no bell entry and sends nothing" do
    owner = account("owner")
    paired!(owner)
    thread = Store.create_thread("T", owner.id)
    Store.archive_thread(thread.id)
    agent_says(thread.id, "in the archive")
    assert sends() == []

    # The words come from the bell entry, through Bell.entry/2 only.
    assert Bell.entry(owner.id, thread.id) == nil
  end

  test "the link is from the configured origin, never the request's host" do
    owner = account("owner")
    paired!(owner)
    thread = Store.create_thread("T", owner.id)

    agent()
    |> Map.put(:host, "evil.example.test")
    |> post("/papi/workshop/agent/messages", %{"thread_id" => thread.id, "text" => "x"})
    |> json_response(200)

    assert [%{text: text}] = sends()
    assert String.ends_with?(text, "\n#{@origin}/workshop/t/#{thread.id}")
    refute text =~ "evil"
  end

  # ---------- The outbox ----------

  test "a 401 turns delivery off, and the panel says so" do
    owner = account("owner")
    paired!(owner)
    thread = Store.create_thread("T", owner.id)
    TestTelegram.answer("sendMessage", fn _ -> {:ok, 401, %{"ok" => false}} end)
    agent_says(thread.id, "x")
    assert length(sends()) == 1

    assert %{"telegram" => %{"enabled" => false, "problem" => "refused"}} =
             ok!(owner, :get, "/telegram")

    # Turning it on again clears it.
    assert %{"telegram" => %{"enabled" => true, "problem" => nil}} =
             ok!(owner, :post, "/telegram/settings", %{"enabled" => true, "excerpt" => false})
  end

  test "retries with backoff, honours retry_after, then drops" do
    owner = account("owner")
    paired!(owner)
    thread = Store.create_thread("T", owner.id)
    counter = :counters.new(1, [])

    TestTelegram.answer("sendMessage", fn _ ->
      :counters.add(counter, 1, 1)

      case :counters.get(counter, 1) do
        1 -> {:ok, 429, %{"ok" => false, "parameters" => %{"retry_after" => 1}}}
        2 -> {:error, :network}
        3 -> {:ok, 502, %{"ok" => false}}
        _ -> {:ok, 200, %{"ok" => true}}
      end
    end)

    agent_says(thread.id, "x")
    assert length(sends()) == 4

    # Always failing: `attempts` tries in all, then dropped.
    TestTelegram.reset()
    TestTelegram.answer("sendMessage", fn _ -> {:ok, 500, %{"ok" => false}} end)
    agent_says(thread.id, "y")
    assert length(sends()) == Keyword.fetch!(Workshop.Config.telegram_tuning(), :attempts)

    # A 400 is not tried again.
    TestTelegram.reset()
    TestTelegram.answer("sendMessage", fn _ -> {:ok, 400, %{"ok" => false}} end)
    agent_says(thread.id, "z")
    assert length(sends()) == 1

    # The waits: retry_after's seconds (capped), else 1, 2, 4 ... times the base.
    assert Telegram.outcome(429, %{"parameters" => %{"retry_after" => 3}}) == {:retry_after, 3}
    assert Telegram.outcome(429, %{}) == :retry
    assert Telegram.outcome(403, %{}) == :refused
    assert Telegram.outcome(503, %{}) == :retry
    assert Telegram.outcome(400, %{}) == :drop

    Application.put_env(:workshop, :telegram_tuning,
      backoff_ms: 1_000,
      max_wait_ms: 60_000,
      attempts: 4
    )

    assert Outbox.delay(1, nil) == 1_000
    assert Outbox.delay(2, nil) == 2_000
    assert Outbox.delay(3, nil) == 4_000
    assert Outbox.delay(1, 3) == 3_000
    assert Outbox.delay(1, 3_600) == 60_000
  end

  test "the queue is bounded: past it the oldest is dropped and counted" do
    Application.put_env(:workshop, :telegram_tuning,
      queue: 3,
      backoff_ms: 5,
      max_wait_ms: 50,
      timeout_ms: 1_000
    )

    gate = self()

    TestTelegram.answer("sendMessage", fn _ ->
      send(gate, {:blocked, self()})

      receive do
        :go -> {:ok, 200, %{"ok" => true}}
      end
    end)

    owner = account("owner")
    %{"code" => code} = ok!(owner, :post, "/telegram/token", %{"token" => @token})
    TestTelegram.put_updates([private_message(1, code)])
    ok!(owner, :post, "/telegram/check")
    # The hello holds the outbox's one task; five more wait behind it.
    assert_receive {:blocked, task}, 1_000

    log =
      capture_log(fn ->
        for i <- 1..5, do: Outbox.push({:send, owner.id, "n#{i}", 1})
        assert %{queued: 3, dropped: 2, busy: true} = Outbox.stats()
      end)

    # Said once a minute, with the count only.
    assert log =~ "the outbox is full; the oldest was dropped (1 so far)"
    refute log =~ "(2 so far)"

    send(task, :go)

    for _ <- 1..3 do
      assert_receive {:blocked, t}, 1_000
      send(t, :go)
    end

    Outbox.await_idle()
    texts = for %{text: t} <- TestTelegram.sends(), do: t
    assert Enum.drop(texts, 1) == ["n3", "n4", "n5"]
  end

  test "a slow Telegram never delays a request" do
    owner = account("owner")
    paired!(owner)
    thread = Store.create_thread("T", owner.id)
    gate = self()

    TestTelegram.answer("sendMessage", fn _ ->
      send(gate, {:blocked, self()})

      receive do
        :go -> {:ok, 200, %{"ok" => true}}
      after
        5_000 -> {:error, :timeout}
      end
    end)

    {micros, _} = :timer.tc(fn -> agent_says(thread.id, "x") end)
    # The request answered while the send is still held.
    assert_receive {:blocked, task}, 1_000
    assert Process.alive?(task)
    assert micros < 1_000_000
    assert %{busy: true} = Outbox.stats()

    # Another request goes through meanwhile.
    {micros, _} = :timer.tc(fn -> agent_says(thread.id, "y") end)
    assert micros < 1_000_000
    send(task, :go)
    assert_receive {:blocked, next}, 1_000
    send(next, :go)
  end

  test "a job that raises is dropped with one line, no crash report, nothing it held" do
    owner = account("owner")
    paired!(owner)
    thread = Store.create_thread("T", owner.id)

    TestTelegram.answer("sendMessage", fn params ->
      raise "boom: " <> params.text
    end)

    log =
      capture_log(fn ->
        agent_says(thread.id, "x")
        Outbox.await_idle()
      end)

    assert log =~ "workshop telegram: a send job failed and was dropped"
    refute log =~ "boom"
    refute log =~ "the_test_token"
    assert %{busy: false, queued: 0} = Outbox.stats()
  end

  test "Remove forgets the token and the chat" do
    owner = account("owner")
    paired!(owner)

    assert %{"telegram" => %{"state" => "none", "bot" => nil}} =
             ok!(owner, :post, "/telegram/remove")

    assert Store.telegram(owner.id) == nil
    thread = Store.create_thread("T", owner.id)
    agent_says(thread.id, "x")
    assert sends() == []
  end
end
