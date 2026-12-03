defmodule Workshop.RulesTest do
  @moduledoc """
  The Workshop's rules (docs/workshop.md), on the handlers with their IO
  stubbed (`Workshop.TestStore`): who may enter (a role, never a view) and
  that everyone else is told 404 before any IO; a member never answers a
  card; an answer is written once; a message's author is the session's;
  quick replies, lengths, refs, titles, status states and images by their
  bytes. The rows are the web tests'.
  """
  use Workshop.DataCase, async: false

  alias Workshop.Handlers.Agent, as: AgentH
  alias Workshop.Handlers.People
  alias Workshop.{Image, Rules, TestStore, Wire}

  @not_found {:error, {:not_found, "Not found"}}

  setup do
    owner = account("owner")
    member = account("member")
    plain = account(nil)
    %{owner: owner.id, member: member.id, plain: plain.id}
  end

  defp thread do
    %{
      id: 7,
      title: "The level sheet",
      archived: false,
      last_message_ms: 1000,
      last_message_id: 40,
      status: nil,
      inserted_ms: 1000,
      created_by: Process.get(:thread_maker)
    }
  end

  defp card(state) do
    %{
      id: 41,
      thread_id: 7,
      author: :agent,
      kind: "approval",
      body: "Ship v538",
      replies: [],
      card: %{
        title: "Ship v538",
        ref: "deploy-v538",
        state: state,
        answered_by_name: nil,
        answered_ms: nil,
        answered_by_id: nil,
        answered_role: nil,
        spent_ms: nil,
        withdrawn_ms: nil
      },
      answer_of: nil,
      images: [],
      inserted_ms: 1000
    }
  end

  defp posted(draft) do
    %{
      id: 50,
      thread_id: draft.thread_id,
      author:
        if(draft.user_id, do: %{user_id: draft.user_id, name: "x", role: nil}, else: :agent),
      kind: draft.kind,
      body: draft.body,
      replies: draft.replies,
      card: nil,
      answer_of: nil,
      images: [],
      inserted_ms: 2000
    }
  end

  # A Workshop with one thread (7, made by the owner) and one card (41):
  # every other IO raises.
  defp with_workshop(card_state, answer_writes?, maker) do
    Process.put(:thread_maker, maker)
    TestStore.strict()
    TestStore.stub(:role, &Workshop.Store.role/1)
    TestStore.stub(:thread, fn id -> if id == 7, do: thread() end)
    TestStore.stub(:agent_thread, fn id -> if id == 7, do: thread() end)
    TestStore.stub(:role_holders, fn -> [] end)
    TestStore.stub(:message, fn id -> if id == 41, do: card(card_state) end)
    TestStore.stub(:post, &posted/1)

    TestStore.stub(:post_budgeted, fn draft, check ->
      case check.(%{day_messages: 0, day_bytes: 0, total_bytes: 0}) do
        :ok -> {:ok, posted(draft)}
        error -> error
      end
    end)

    TestStore.stub(:answer, fn _, _, _ -> answer_writes? end)
    TestStore.stub(:withdraw, fn _ -> true end)
    TestStore.stub(:mark_read, fn _, _, _ -> :ok end)
    TestStore.stub(:announce, fn _ -> :ok end)
    # A bell that rang: what an owner's Telegram is told (Workshop.Bell.rang/1).
    TestStore.stub(:ring, fn _ -> :ok end)
    TestStore.stub(:usage, fn _ -> %{day_messages: 0, day_bytes: 0, total_bytes: 0} end)
    TestStore.stub(:card_ref_taken?, fn _ -> false end)
    TestStore.stub(:threads, fn _, _, _ -> [] end)
    TestStore.stub(:pending_threads, fn _ -> [] end)
    TestStore.stub(:messages, fn _, _, _ -> [] end)
    TestStore.stub(:messages, fn _, _, _, _ -> [] end)
    TestStore.stub(:create_thread, fn title, _, _ -> %{thread() | id: 8, title: title} end)
  end

  defp ctx(c), do: with_workshop("pending", true, c.owner)

  test "everyone without a role is told nothing exists, before any Workshop IO", c do
    # Strict, and only the role is real: a refusal reaches no other IO.
    TestStore.strict()
    TestStore.stub(:role, &Workshop.Store.role/1)

    for reader <- [nil, c.plain, "not-a-uuid", ""] do
      assert People.threads_json(reader, nil, 0) == @not_found
      assert People.archived_json(reader, nil, 0) == @not_found
      assert People.all_json(reader, nil, 0) == @not_found
      assert People.thread_json(reader, "7", nil, 0) == @not_found
      assert People.post_json(reader, nil, "hi", nil, nil, [], 0) == @not_found
      assert People.rename_json(reader, "7", %{"title" => "x"}, 0) == @not_found
      assert People.archive_json(reader, "7") == @not_found
      assert People.unarchive_json(reader, "7", 0) == @not_found
      assert People.read_json(reader, "7", %{"message_id" => 1}) == @not_found
      assert People.answer_json(reader, "41", %{"answer" => "approve"}) == @not_found
      assert People.file(reader, "1") == @not_found
      assert People.upload_admit(reader) == @not_found
      assert People.join(reader, "lobby") == @not_found
      assert Workshop.Handlers.Releases.list_json(reader, nil) == @not_found
      assert Rules.shown_role(reader) == nil
      assert Workshop.me(reader) == nil
      refute Workshop.enter?(reader)
      assert Workshop.Bell.notes(reader) == []
      assert Workshop.Bell.unread(reader) == 0
      assert Workshop.Bell.mark(reader, "7", 1) == :ok
    end
  end

  test "a role-holder enters", c do
    ctx(c)
    assert Rules.shown_role(c.owner) == "owner"
    assert Rules.shown_role(c.member) == "member"
    assert {:ok, _} = People.threads_json(c.member, nil, 0)
    assert {:ok, "member"} = People.join(c.member, "7")
    # A thread that does not exist is the same 404.
    assert {:error, {:not_found, _}} = People.join(c.member, "999")
  end

  defp listed(id, order, pending) do
    %{
      thread: %{thread() | id: id, archived: pending and id > 100},
      unread: 0,
      pending: pending,
      order_us: order,
      preview: nil
    }
  end

  # 75 threads, ids 1..75, the newest first (id 75 at the top); thread 300,
  # archived, holds a card waiting for the owner and is also the newest.
  defp with_many_threads do
    all = Enum.map(75..1//-1, &listed(&1, &1 * 10, false))

    TestStore.stub(:threads, fn _, before, limit ->
      all
      |> Enum.filter(fn l ->
        case before do
          {us, id} -> l.order_us < us or (l.order_us == us and l.thread.id < id)
          nil -> true
        end
      end)
      |> Enum.take(limit)
    end)

    TestStore.stub(:pending_threads, fn _ -> [listed(300, 9999, true)] end)
  end

  defp walk(reader, before, seen) do
    {shown, next} = People.list_page(reader, false, before)
    seen = seen ++ Enum.map(shown, & &1.thread.id)
    if next, do: walk(reader, next, seen), else: seen
  end

  test "the list pages so no thread is out of reach", c do
    ctx(c)
    with_many_threads()
    assert walk(c.member, nil, []) == Enum.to_list(75..1//-1)
    {first, next} = People.list_page(c.member, false, nil)
    assert length(first) == People.list_page_size()
    assert next == {460, 46}
    assert People.parse_cursor("460_46") == {460, 46}
    assert People.parse_cursor("x_46") == nil
    # A person's cursor says whether it is still among their pins.
    assert People.parse_cursor("1_2_3") == {1, 2, 3}
    assert People.parse_cursor("0_2_3") == {0, 2, 3}
    assert People.parse_cursor("2_2_3") == nil
    assert People.parse_cursor("1_2_3_4") == nil
    assert People.cursor_to_string({1, 2, 3}) == "1_2_3"
    assert People.parse_cursor("1_0") == nil
    assert People.parse_cursor(nil) == nil
  end

  test "a card waiting for the owner is pinned, even archived", c do
    ctx(c)
    with_many_threads()
    {[top | _], _} = People.list_page(c.owner, true, nil)
    assert top.thread.id == 300 and top.pending and top.thread.archived
    {second, _} = People.list_page(c.owner, true, {460, 46})
    refute Enum.any?(second, &(&1.thread.id == 300))
    {members, _} = People.list_page(c.member, false, nil)
    refute Enum.any?(members, &(&1.thread.id == 300))
    # On the wire: `needs_you` for the owner only.
    {:ok, owner} = People.threads_json(c.owner, nil, 0)
    assert owner =~ ~s("needs_you":true)
    assert owner =~ ~s("more":")
    {:ok, member} = People.threads_json(c.member, nil, 0)
    refute member =~ ~s("needs_you":true)
    # The agent's list pins it too.
    {:ok, said} = AgentH.threads_json(Workshop.Agents.deployer(), nil, 0)
    assert said =~ ~s("id":300)
    assert said =~ ~s("pending_card":true)
  end

  test "a member cannot answer a card", c do
    ctx(c)

    assert {:error, {:not_found, _}} =
             People.answer_json(c.member, "41", %{"answer" => "approve"})
  end

  test "the owner answers once", c do
    ctx(c)
    assert {:ok, _} = People.answer_json(c.owner, "41", %{"answer" => "approve"})
    # Answered already: refused before any write.
    with_workshop("approved", true, c.owner)

    assert {:error, {:conflict, "answered", _}} =
             People.answer_json(c.owner, "41", %{"answer" => "decline"})

    # Lost the race to another tap (this owner's or another's): the write
    # said no, and the card reads answered after it.
    with_workshop("pending", false, c.owner)
    Process.put(:reads, 0)

    TestStore.stub(:message, fn id ->
      if id == 41 do
        reads = Process.put(:reads, Process.get(:reads) + 1)
        card(if reads == 0, do: "pending", else: "approved")
      end
    end)

    assert {:error, {:conflict, "answered", _}} =
             People.answer_json(c.owner, "41", %{"answer" => "approve"})

    # The write said no and the card is still pending: the answerer's
    # owner role was taken between the door and the write. For them the
    # card is not there, as for a member.
    with_workshop("pending", false, c.owner)

    assert {:error, {:not_found, _}} =
             People.answer_json(c.owner, "41", %{"answer" => "approve"})

    ctx(c)

    assert {:error, {:invalid, _, "Approve or decline."}} =
             People.answer_json(c.owner, "41", %{"answer" => "yes"})

    assert {:error, {:invalid, _, "That is not a request."}} =
             People.answer_json(c.owner, "41", %{"answer" => 1})

    assert {:error, {:invalid, _, "That is not a request."}} =
             People.answer_json(c.owner, "41", %{"_json" => []})

    # A message that is not a card is not there.
    assert {:error, {:not_found, _}} = People.answer_json(c.owner, "40", %{"answer" => "approve"})
  end

  test "the author is the session's account", c do
    ctx(c)
    {:ok, body} = People.post_json(c.member, "7", "  hello  ", nil, "c-1", [], 0)
    assert body =~ ~s("id":"#{c.member}")
    assert body =~ ~s("body":"hello")
    assert body =~ ~s("client_ref":"c-1")
    # A client ref that is no ref, or too long, is not echoed.
    {:ok, body} = People.post_json(c.member, "7", "x", nil, "a b", [], 0)
    assert body =~ ~s("client_ref":null)
    {:ok, body} = People.post_json(c.member, "7", "x", nil, String.duplicate("a", 41), [], 0)
    assert body =~ ~s("client_ref":null)
  end

  test "lengths are capped", c do
    ctx(c)
    long = String.duplicate("a", 8001)
    long_message = Rules.long_message()
    empty_message = Rules.empty_message()

    assert {:error, {:invalid, _, ^long_message}} =
             People.post_json(c.owner, "7", long, nil, nil, [], 0)

    assert {:error, {:invalid, _, ^empty_message}} =
             People.post_json(c.owner, "7", "  ", nil, nil, [], 0)

    assert {:ok, _} = Rules.check_text(String.duplicate("a", 8000), false)
    # Few characters, many bytes.
    assert {:error, ^long_message} = Rules.check_text(String.duplicate("👨‍👩‍👧‍👦", 1500), false)
    # A NUL is never stored.
    assert {:error, ^empty_message} = Rules.check_text("a\0b", false)
    # Words may be empty only when images carry the message.
    assert {:ok, ""} = Rules.check_text("  ", true)
  end

  test "line breaks are one character whatever the door sent" do
    assert Rules.check_text("One\r\ntwo\r\n\r\nthree\r\n", false) == {:ok, "One\ntwo\n\nthree"}
    assert Rules.check_text("old\rmac", false) == {:ok, "old\nmac"}
    assert Rules.check_text("plain\nlf", false) == {:ok, "plain\nlf"}
  end

  test "a new thread is titled from its first message" do
    assert Rules.title_from("Fix the dice\nthey stick") == "Fix the dice"
    assert Rules.title_from("") == "New thread"
    long = "The level sheet should open from the home and show every level clearly"
    title = Rules.title_from(long)
    assert String.ends_with?(title, "…")
    assert String.length(title) <= Rules.auto_title() + 1
    assert title == "The level sheet should open from the home and…"
    assert Rules.check_title("   ") == nil
    assert Rules.check_title(" a\tb\nc ") == "a b c"
    assert Rules.check_title(String.duplicate("x", 100)) == String.duplicate("x", 80)
  end

  test "quick replies are four of forty", c do
    ctx(c)
    assert {:ok, ["Yes", "Later"]} = Rules.check_replies(["Yes", " Later "])
    assert {:error, _} = Rules.check_replies(["a", "b", "c", "d", "e"])
    assert {:error, _} = Rules.check_replies([String.duplicate("x", 41)])
    assert {:error, _} = Rules.check_replies([""])
    assert {:ok, _} = Rules.check_replies([String.duplicate("x", 40)])

    assert {:error, {:invalid, _, _}} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "x", "replies" => ~w(a b c d e)},
               [],
               0
             )
  end

  test "a status is a known state and goes stale" do
    assert {:ok, nil} = Rules.check_status("idle", "x", 0)
    assert {:error, _} = Rules.check_status("napping", "x", 0)
    {:ok, status} = Rules.check_status("building", "the sheet", 1000)
    assert Rules.live_status(status, 1000 + Rules.status_ttl_ms() - 1) == status
    assert Rules.live_status(status, 1000 + Rules.status_ttl_ms()) == nil
    assert Rules.live_status(%{state: "idle", text: "", at_ms: 0}, 0) == nil
    assert Rules.live_status(nil, 0) == nil
  end

  test "the agent token is required and long" do
    eq = &(&1 == &2)
    secret = String.duplicate("k", 32)
    assert AgentH.authorized?(secret, secret, eq)
    refute AgentH.authorized?(secret, "nope", eq)
    refute AgentH.authorized?(secret, nil, eq)
    refute AgentH.authorized?(nil, secret, eq)
    short = String.duplicate("k", 31)
    refute AgentH.authorized?(short, short, eq)
    assert AgentH.bearer("Bearer abc") == "abc"
    assert AgentH.bearer("Bearer  abc ") == "abc"
    assert AgentH.bearer("Bearer  ") == nil
    assert AgentH.bearer("abc") == nil
    assert AgentH.bearer("Basic abc") == nil
    assert AgentH.bearer(nil) == nil
    # No token configured: 404 before anything is counted.
    TestStore.strict()
    assert {:error, {:not_found, _}} = AgentH.admit(nil, "Bearer x", "src", eq)
    assert {:error, {:not_found, _}} = AgentH.admit("", "Bearer x", "src", eq)
    assert Workshop.Limiter.used({"workshop_agent:src:minute", 240, 60}) == 0
  end

  test "a stranger over the budget is still told nothing exists" do
    # A wrong token past its address's minute is 404, never a 429 that would
    # say the API is switched on; the agent itself past it is a 429.
    eq = &(&1 == &2)
    secret = String.duplicate("k", 32)

    for _ <- 1..240, do: Workshop.Limiter.allow([{"workshop_agent:src:minute", 240, 60}])

    assert {:error, {:not_found, _}} = AgentH.admit(secret, "Bearer wrong", "src", eq)
    assert {:error, {:not_found, _}} = AgentH.admit(secret, nil, "src", eq)

    assert {:error, {:limited, "rate_limited", "Slow down.", s}} =
             AgentH.admit(secret, "Bearer " <> secret, "src", eq)

    assert s >= 1
    # Another address is not spent.
    assert {:ok, %{kind: "deployer"}} = AgentH.admit(secret, "Bearer " <> secret, "other", eq)
  end

  test "numbers past the bound are nothing", c do
    ctx(c)
    assert Rules.parse_bounded("42") == {:ok, 42}
    assert Rules.parse_bounded("4611686018427387904") == {:ok, Rules.max_number()}
    assert Rules.parse_bounded("4611686018427387905") == :error
    assert Rules.parse_bounded("99999999999999999999999999") == :error
    assert Rules.parse_bounded("-1") == :error
    assert Rules.parse_bounded("1e9") == :error
    assert Rules.parse_bounded("") == :error
    assert Rules.parse_bounded(" 1") == :error
    assert Rules.parse_bounded(nil) == :error
    assert People.parse_cursor("99999999999999999999_1") == nil
    assert People.parse_cursor("1_99999999999999999999") == nil
    # A door told an enormous id is told it is not there.
    assert People.thread_json(c.owner, "99999999999999999999999", nil, 0) == @not_found

    assert {:error, {:not_found, _}} =
             AgentH.card_json(Workshop.Agents.deployer(), "99999999999999999999999")
  end

  test "only an approved card is spent", c do
    with_workshop("pending", true, c.owner)
    TestStore.stub(:spend, fn _ -> :ok end)

    assert {:error, {:conflict, "not_approved", _}} =
             AgentH.spend_json(Workshop.Agents.deployer(), "41")

    assert {:error, {:not_found, _}} = AgentH.spend_json(Workshop.Agents.deployer(), "50")
    assert {:error, {:not_found, _}} = AgentH.spend_json(Workshop.Agents.deployer(), "x")
  end

  test "a ref is short and plain" do
    assert {:ok, "deploy-v538"} = Rules.check_ref("deploy-v538")
    assert {:ok, _} = Rules.check_ref("merge-a/b:c#d@e_f.g")
    assert {:error, _} = Rules.check_ref("")
    assert {:error, _} = Rules.check_ref("a b")
    assert {:error, _} = Rules.check_ref("<script>")
    assert {:error, _} = Rules.check_ref(String.duplicate("a", 65))
    assert {:ok, _} = Rules.check_ref(String.duplicate("a", 64))
  end

  test "over 64 characters, only deploy- or merge- and a full SHA-256 commit" do
    hex64 = String.duplicate("c3", 32)
    hex40 = String.duplicate("a1", 20)

    # The two long shapes, 71 and 70 characters; the 40-hex forms as before.
    for ref <- ["deploy-" <> hex64, "merge-" <> hex64, "deploy-" <> hex40, "merge-" <> hex40] do
      assert Rules.check_ref(ref) == {:ok, ref}, ref
    end

    refused = [
      "deploy-" <> hex64 <> "c",
      "merge-" <> hex64 <> "c",
      "deploy-" <> String.slice(hex64, 0, 63),
      "merge-" <> String.slice(hex64, 0, 63),
      "deploy-" <> String.upcase(hex64),
      "merge-" <> String.upcase(hex64),
      "deploy-" <> String.duplicate("g", 64),
      "deploy-" <> String.duplicate("a/", 32),
      "release-" <> hex64,
      "Deploy-" <> hex64,
      "deploy_" <> hex64,
      "deploy-" <> hex64 <> "\n",
      "x" <> "deploy-" <> hex64,
      String.duplicate("a", 65),
      String.duplicate("a", 71)
    ]

    for ref <- refused, do: assert({:error, _} = Rules.check_ref(ref), inspect(ref))

    # A client's message id keeps the plain rule (and its 40-byte cap).
    assert Workshop.Handlers.People.clean_client_ref("deploy-" <> hex64) == nil
  end

  test "shortcuts depend on the role" do
    assert length(Rules.shortcuts("owner")) == 5

    assert Rules.shortcuts("member") == [
             {:send, "Status?"},
             {:send, "Show me stills"},
             {:attach, "New nit"}
           ]

    assert Jason.encode!(People.shortcuts_json("member")) ==
             ~s([{"label":"Status?","action":"send"},{"label":"Show me stills","action":"send"},) <>
               ~s({"label":"New nit","action":"attach"}])
  end

  test "budgets are one rule" do
    fresh = %{day_messages: 0, day_bytes: 0, total_bytes: 0}
    assert :ok = Rules.budget(fresh, 6_000_000)
    day = Rules.day_full_message()
    store = Rules.store_full_message()
    assert {:error, ^day} = Rules.budget(%{fresh | day_messages: Rules.day_messages()}, 0)
    assert {:error, ^day} = Rules.budget(%{fresh | day_bytes: Rules.day_bytes() - 10}, 11)
    assert {:error, ^store} = Rules.budget(%{fresh | total_bytes: Rules.total_bytes()}, 1)
    # A message with no images never meets the store's cap.
    assert :ok = Rules.budget(%{fresh | total_bytes: Rules.total_bytes()}, 0)
  end

  test "a day spent refuses the post", c do
    ctx(c)

    TestStore.stub(:usage, fn _ ->
      %{day_messages: Rules.day_messages(), day_bytes: 0, total_bytes: 0}
    end)

    assert {:error, {:limited, "workshop_budget", _, 3600}} =
             People.post_json(c.owner, "7", "hi", nil, nil, [], 0)
  end

  # The agent's Workshop, where the write asserts what it was handed and
  # the store's check sees `total` bytes already stored.
  defp agent_ctx(c, total, expect_uploads) do
    ctx(c)
    test = self()
    TestStore.stub(:usage, fn _ -> %{day_messages: 0, day_bytes: 0, total_bytes: total} end)

    TestStore.stub(:post_budgeted, fn draft, check ->
      send(test, {:uploads, length(draft.uploads), draft.user_id})

      case check.(%{
             day_messages: Rules.day_messages(),
             day_bytes: Rules.day_bytes(),
             total_bytes: total
           }) do
        :ok -> {:ok, posted(draft)}
        error -> error
      end
    end)

    expect_uploads
  end

  test "the agent posts images under a person's checks", c do
    png = png()
    # One image, the words may be empty; a thread id may come as a form's string.
    agent_ctx(c, 0, 1)

    assert {:ok, _} =
             AgentH.post_json(Workshop.Agents.deployer(), %{"thread_id" => "7"}, [png], 0)

    assert_received {:uploads, 1, nil}

    assert {:ok, _} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "Two options"},
               List.duplicate(png, 4),
               0
             )

    assert_received {:uploads, 4, nil}
    # No words and no image is nothing to say.
    empty = Rules.empty_message()

    assert {:error, {:invalid, _, ^empty}} =
             AgentH.post_json(Workshop.Agents.deployer(), %{"thread_id" => 7}, [], 0)

    # The agent's stills: ten on a message; an eleventh is refused whole.
    assert {:ok, _} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "Ten"},
               List.duplicate(png, 10),
               0
             )

    assert {:error, {:invalid, _, "Up to 10 images."}} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "x"},
               List.duplicate(png, 11),
               0
             )

    # An SVG or HTML is no image, whatever it is called.
    not_image = People.not_an_image_message()

    assert {:error, {:invalid, _, ^not_image}} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "x"},
               [~s(<svg xmlns="http://www.w3.org/2000/svg"></svg>)],
               0
             )

    assert {:error, {:invalid, _, _}} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "x"},
               ["<html><script>x</script></html>"],
               0
             )

    # Over 6 MB.
    big = png <> :binary.copy(<<0>>, 6_000_001)
    big_message = People.big_image_message()

    assert {:error, {:invalid, _, ^big_message}} =
             AgentH.post_json(Workshop.Agents.deployer(), %{"thread_id" => 7}, [big], 0)

    # The agent has no day's budget, but its images count against the store.
    agent_ctx(c, Rules.total_bytes(), 1)
    store = Rules.store_full_message()

    assert {:error, {:limited, "workshop_budget", ^store, _}} =
             AgentH.post_json(Workshop.Agents.deployer(), %{"thread_id" => 7}, [png], 0)

    # Words alone never meet the store's cap.
    assert {:ok, _} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "Done"},
               [],
               0
             )

    # A thread id of another type, a text that is no string: not a request.
    for body <- [
          %{"thread_id" => 7.5, "text" => "x"},
          %{"thread_id" => true, "text" => "x"},
          %{"thread_id" => 7, "text" => nil},
          %{"thread_id" => 7, "text" => 1},
          %{"thread_id" => 7, "text" => "x", "replies" => "a"},
          %{"thread_id" => 7, "text" => "x", "title" => 1},
          %{"thread_id" => 7, "text" => "x", "kind" => 1}
        ] do
      assert {:error, {:invalid, _, "That is not a request."}} =
               AgentH.post_json(Workshop.Agents.deployer(), body, [], 0),
             inspect(body)
    end

    assert {:error, {:invalid, _, "A kind is text or status."}} =
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => 7, "text" => "x", "kind" => "card"},
               [],
               0
             )

    # A thread id that is words names no thread.
    assert @not_found ==
             AgentH.post_json(
               Workshop.Agents.deployer(),
               %{"thread_id" => "seven", "text" => "x"},
               [],
               0
             )
  end

  test "a card holds up to ten images", c do
    png = png()

    card = fn files ->
      AgentH.approval_json(Workshop.Agents.deployer(), "7", "Ship", "b", "deploy-2", files)
    end

    agent_ctx(c, 0, 3)
    assert {:ok, _} = card.([png, png, png])
    assert {:ok, _} = card.(List.duplicate(png, 10))
    assert {:error, {:invalid, _, "Up to 10 images."}} = card.(List.duplicate(png, 11))
    agent_ctx(c, Rules.total_bytes(), 1)
    assert {:error, {:limited, "workshop_budget", _, _}} = card.([png])
    # A card needs a title and a ref.
    assert {:error, {:invalid, _, "A card needs a title."}} =
             AgentH.approval_json(Workshop.Agents.deployer(), "7", nil, "b", "r", [])

    assert {:error, {:invalid, _, "A card needs a title."}} =
             AgentH.approval_json(Workshop.Agents.deployer(), "7", " \n ", "b", "r", [])

    assert {:error, {:invalid, _, "A ref is" <> _}} =
             AgentH.approval_json(Workshop.Agents.deployer(), "7", "T", "b", nil, [])

    assert @not_found == AgentH.approval_json(Workshop.Agents.deployer(), nil, "T", "b", "r", [])
    assert @not_found == AgentH.approval_json(Workshop.Agents.deployer(), "8", "T", "b", "r", [])
  end

  test "the agent withdraws only a waiting card", c do
    with_workshop("pending", true, c.owner)
    assert {:ok, _} = AgentH.withdraw_json(Workshop.Agents.deployer(), "41")
    # A second time keeps the first: nothing is written again.
    with_workshop("withdrawn", true, c.owner)
    TestStore.stub(:withdraw, fn _ -> raise "a withdrawn card is not written again" end)
    {:ok, body} = AgentH.withdraw_json(Workshop.Agents.deployer(), "41")
    assert body =~ ~s("state":"withdrawn")
    assert body =~ ~s("withdrawn":true)
    # An answered card stays answered.
    with_workshop("approved", true, c.owner)

    assert {:error, {:conflict, "not_pending", _}} =
             AgentH.withdraw_json(Workshop.Agents.deployer(), "41")

    with_workshop("declined", true, c.owner)

    assert {:error, {:conflict, "not_pending", _}} =
             AgentH.withdraw_json(Workshop.Agents.deployer(), "41")

    # Not a card, or nothing: not there.
    with_workshop("pending", true, c.owner)
    assert {:error, {:not_found, _}} = AgentH.withdraw_json(Workshop.Agents.deployer(), "40")
    assert {:error, {:not_found, _}} = AgentH.withdraw_json(Workshop.Agents.deployer(), "x")
  end

  test "a withdrawn card is never answered, approved or spent", c do
    with_workshop("withdrawn", true, c.owner)
    withdrawn = Rules.withdrawn_message()

    assert {:error, {:conflict, "withdrawn", ^withdrawn}} =
             People.answer_json(c.owner, "41", %{"answer" => "approve"})

    # A member is still told it is not there.
    assert {:error, {:not_found, _}} =
             People.answer_json(c.member, "41", %{"answer" => "approve"})

    assert {:error, {:conflict, "not_approved", _}} =
             AgentH.spend_json(Workshop.Agents.deployer(), "41")

    refute Wire.approved_by_owner?(%{
             state: "withdrawn",
             answered_role: "owner"
           })

    # The card reads pending both times and the write says no: the
    # answerer is no longer an owner (the write lands only for one), so
    # for them the card is not there.
    with_workshop("pending", false, c.owner)

    assert {:error, {:not_found, _}} =
             People.answer_json(c.owner, "41", %{"answer" => "approve"})

    # The card read pending, then the agent's withdrawal landed before the
    # tap's write: the write matches nothing and the card now reads
    # withdrawn, so the owner is told so, and no answer row is posted.
    Process.put(:withdraw_won, false)

    TestStore.stub(:message, fn id ->
      if id == 41, do: card(if Process.get(:withdraw_won), do: "withdrawn", else: "pending")
    end)

    TestStore.stub(:answer, fn _, _, _ ->
      Process.put(:withdraw_won, true)
      false
    end)

    TestStore.stub(:post, fn _ -> raise "a tap that lost posts no answer" end)

    assert {:error, {:conflict, "withdrawn", ^withdrawn}} =
             People.answer_json(c.owner, "41", %{"answer" => "approve"})

    # And the other way: the tap landed first, so the withdrawal's write
    # matches nothing and the card reads approved: 409, nothing announced.
    Process.put(:tap_won, false)

    TestStore.stub(:message, fn id ->
      if id == 41, do: card(if Process.get(:tap_won), do: "approved", else: "pending")
    end)

    TestStore.stub(:withdraw, fn _ ->
      Process.put(:tap_won, true)
      false
    end)

    TestStore.stub(:announce, fn _ -> raise "a withdrawal that lost announces nothing" end)

    assert {:error, {:conflict, "not_pending", _}} =
             AgentH.withdraw_json(Workshop.Agents.deployer(), "41")

    # The tap and a withdrawal raced, and the withdrawal won: the second
    # withdrawal call keeps the first.
    TestStore.stub(:message, fn id ->
      if id == 41, do: card(if Process.get(:tap_won), do: "withdrawn", else: "pending")
    end)

    Process.put(:tap_won, false)
    assert {:ok, body} = AgentH.withdraw_json(Workshop.Agents.deployer(), "41")
    assert body =~ ~s("state":"withdrawn")
  end

  test "only the maker or the owner manages a thread", c do
    assert Rules.may_manage?("a", "member", "a")
    assert Rules.may_manage?("x", "owner", "a")
    refute Rules.may_manage?("b", "member", "a")
    refute Rules.may_manage?("b", "member", nil)
    # The seeded thread is the owner's: a member is told it is not there.
    ctx(c)
    assert @not_found == People.rename_json(c.member, "7", %{"title" => "x"}, 0)
    assert @not_found == People.archive_json(c.member, "7")
    assert @not_found == People.unarchive_json(c.member, "7", 0)
    # The owner renames: a name is needed, and a body that is no title is no request.
    TestStore.stub(:rename_thread, fn _, _ -> :ok end)
    assert {:ok, body} = People.rename_json(c.owner, "7", %{"title" => " New\nname "}, 0)
    assert body =~ ~s("title":"New name")

    assert {:error, {:invalid, _, "Give it a name."}} =
             People.rename_json(c.owner, "7", %{"title" => "  "}, 0)

    assert {:error, {:invalid, _, "That is not a request."}} =
             People.rename_json(c.owner, "7", %{"title" => 5}, 0)
  end

  test "a reader's mark moves only within the thread", c do
    ctx(c)
    test = self()
    TestStore.stub(:mark_read, fn u, t, m -> send(test, {:marked, u, t, m}) end)
    assert {:ok, _} = People.read_json(c.member, "7", %{"message_id" => 40})
    assert_received {:marked, _, 7, 40}
    assert {:ok, _} = People.read_json(c.member, "7", %{"message_id" => 41})
    assert {:ok, _} = People.read_json(c.member, "7", %{"message_id" => 0})
    refute_received {:marked, _, _, _}

    assert {:error, {:invalid, _, "That is not a request."}} =
             People.read_json(c.member, "7", %{"message_id" => "40"})

    assert {:error, {:invalid, _, "That is not a request."}} =
             People.read_json(c.member, "7", %{"message_id" => 40.0})
  end

  test "approved_by_owner reads the role at answer" do
    card = fn state, role -> %{state: state, answered_role: role} end
    assert Wire.approved_by_owner?(card.("approved", "owner"))
    refute Wire.approved_by_owner?(card.("approved", "member"))
    refute Wire.approved_by_owner?(card.("approved", nil))
    refute Wire.approved_by_owner?(card.("declined", "owner"))
    refute Wire.approved_by_owner?(card.("pending", "owner"))
  end

  test "a card ref names one card", c do
    ctx(c)
    TestStore.stub(:card_ref_taken?, fn _ -> true end)

    assert {:error, {:conflict, "ref_taken", _}} =
             AgentH.approval_json(Workshop.Agents.deployer(), "7", "Ship", "b", "deploy-1", [])
  end

  test "huge images are refused" do
    # A tiny PNG header naming 12,001 x 10 and one naming 7,000 x 7,000.
    png = fn w, h ->
      <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0::32, "IHDR", w::32, h::32, 0::32>>
    end

    assert {:ok, _} = Image.sniff(png.(12_000, 10))
    assert :error = Image.sniff(png.(12_001, 10))
    assert :error = Image.sniff(png.(7000, 7000))
    assert {:ok, _} = Image.sniff(png.(6000, 6000))
    assert :error = Image.sniff(png.(0, 10))
  end

  test "images are known by their bytes" do
    assert {:ok, %{content_type: "image/png", width: 1, height: 1}} = Image.sniff(png())
    gif = <<"GIF89a", 3, 0, 2, 0, 0, 0, 0>>
    assert {:ok, %{content_type: "image/gif", width: 3, height: 2}} = Image.sniff(gif)
    assert {:ok, %{content_type: "image/gif"}} = Image.sniff(<<"GIF87a", 3, 0, 2, 0>>)
    jpeg = <<0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 0, 0, 0xFF, 0xC0, 0, 11, 8, 0, 20, 0, 30, 3>>
    assert {:ok, %{content_type: "image/jpeg", width: 30, height: 20}} = Image.sniff(jpeg)
    # Fill bytes before a marker, and a DHT (C4) that is no frame.
    jpeg2 =
      <<0xFF, 0xD8, 0xFF, 0xFF, 0xC4, 0, 3, 0, 0xFF, 0xC2, 0, 11, 8, 0, 5, 0, 6, 3>>

    assert {:ok, %{content_type: "image/jpeg", width: 6, height: 5}} = Image.sniff(jpeg2)
    # The scan starts (DA) before any frame: no size, no image.
    assert :error = Image.sniff(<<0xFF, 0xD8, 0xFF, 0xDA, 0, 2>>)
    # A segment that runs past the end.
    assert :error = Image.sniff(<<0xFF, 0xD8, 0xFF, 0xE0, 0, 99, 0>>)

    webp =
      <<"RIFF", 0, 0, 0, 0, "WEBP", "VP8X", 10, 0, 0, 0, 0, 0, 0, 0, 99, 0, 0, 49, 0, 0>>

    assert {:ok, %{content_type: "image/webp", width: 100, height: 50}} = Image.sniff(webp)

    lossy =
      <<"RIFF", 0::32, "WEBP", "VP8 ", 0::32, 0::24, 0x9D, 0x01, 0x2A, 40::little-16,
        30::little-16>>

    assert {:ok, %{width: 40, height: 30}} = Image.sniff(lossy)
    # Lossless: 14 bits of width-1, then 14 of height-1.
    bits = 39 + 29 * 16_384
    lossless = <<"RIFF", 0::32, "WEBP", "VP8L", 0::32, 0x2F, bits::little-32>>
    assert {:ok, %{width: 40, height: 30}} = Image.sniff(lossless)
    assert :error = Image.sniff(~s(<svg xmlns="http://www.w3.org/2000/svg"/>))
    assert :error = Image.sniff("<html>")
    assert :error = Image.sniff("")
    assert {:error, _} = People.check_images(List.duplicate(png(), 5))
    not_image = People.not_an_image_message()
    assert {:error, ^not_image} = People.check_images(["%PDF-1.4"])
    assert {:ok, [%{bytes: _}]} = People.check_images([png()])
  end

  test "the agent's images: ten, every byte cap the same" do
    ten = List.duplicate(png(), 10)

    assert {:ok, uploads} =
             People.check_images_up_to(
               ten,
               Rules.max_agent_images(),
               People.too_many_agent_images_message()
             )

    assert length(uploads) == 10

    assert {:error, "Up to 10 images."} =
             People.check_images_up_to(
               [png() | ten],
               Rules.max_agent_images(),
               People.too_many_agent_images_message()
             )

    # The sizes on disk, before a byte is read: the agent's door.
    assert :ok = AgentH.sizes_json(List.duplicate(2_000_000, 10))

    assert {:error, {:invalid, "validation_failed", "Up to 10 images."}} =
             AgentH.sizes_json(List.duplicate(1, 11))

    big = People.big_image_message()
    assert {:error, {:invalid, "validation_failed", ^big}} = AgentH.sizes_json([6_000_001])

    # Ten at 6 MB would be 60 MB: 24 MB together is the most.
    assert {:error,
            {:invalid, "validation_failed", "The images on one message are 24 MB at most."}} =
             AgentH.sizes_json(List.duplicate(6_000_000, 5))

    assert :ok = AgentH.sizes_json(List.duplicate(2_400_000, 10))
    # A person's message: four, unchanged, and their four at 6 MB pass.
    assert :ok = People.check_sizes(List.duplicate(6_000_000, 4))
    too_many = People.too_many_images_message()
    assert {:error, ^too_many} = People.check_sizes(List.duplicate(1, 5))
    assert {:error, _} = People.sizes_json(List.duplicate(1, 10))
  end

  test "the agent's message on the wire names no words but its own" do
    message = %{
      id: 9,
      thread_id: 7,
      author: %{user_id: "u", name: "Bea", role: "member"},
      kind: "answer",
      body: "Ship it",
      replies: [],
      card: nil,
      answer_of: card("approved") |> put_in([:card, :answered_role], "owner"),
      images: [%{id: 3, content_type: "image/png", size: 1, width: 1, height: 1}],
      inserted_ms: 5
    }

    json = Jason.encode!(Wire.agent_message_json(message, "T"))

    assert json ==
             ~s({"id":9,"thread_id":7,"thread_title":"T","kind":"answer","author":"user",) <>
               ~s("author_id":"u","name":"Bea","role":"member","text":"Ship it","replies":[],) <>
               ~s("file_ids":[3],"approval":{"message_id":41,"ref":"deploy-v538","title":"Ship v538",) <>
               ~s("state":"approved","approved_by_owner":true,"answered_by":null,"answered_at_ms":null},) <>
               ~s("at_ms":5,"ref":null,"agent":null,"truth":null,"cites":[],"correction":null})
  end
end
