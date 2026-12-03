defmodule Workshop.ReleasesRulesTest do
  @moduledoc """
  The Workshop's releases (docs/workshop.md, "Releases"), on stubbed IO:
  what an entry may hold, the ISO 8601 times the agent may give, the live
  version beside this node's build (and the note when no entry speaks for
  it), the page and its cursor, the upsert's draft, and that nobody
  without a role reaches any of it. The rows are the web tests'.
  """
  use Workshop.DataCase, async: false

  alias Workshop.Handlers.Releases, as: Handler
  alias Workshop.{Releases, Rules, TestStore}

  @sha "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"
  @other "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"
  # 2026-11-29T12:40:00Z.
  @now 1_795_956_000_000

  defp entry(n, sha) do
    %{
      id: n,
      version: "v#{n}",
      number: n,
      sha: sha,
      body: "Entry.",
      threads: [%{id: 7, title: "Point numbers"}],
      shipped_ms: @now - (600 - n) * 1000,
      inserted_ms: @now
    }
  end

  # Releases v1..v`count`, the newest `sha`, the rest `other`; this node
  # runs `build`.
  defp with_releases(count, build) do
    all = Enum.map(count..1//-1, &entry(&1, if(&1 == count, do: @sha, else: @other)))
    TestStore.strict()
    TestStore.stub(:role, &Workshop.Store.role/1)

    TestStore.stub(:releases, fn before, limit ->
      all |> Enum.filter(&(before == nil or &1.number < before)) |> Enum.take(limit)
    end)

    TestStore.stub(:build_sha, fn -> build end)
  end

  defp list(member, before) do
    {:ok, body} = Handler.list_json(member, before)
    body
  end

  test "versions are v and a number" do
    assert Releases.check_version("v553") == {:ok, {"v553", 553}}
    assert Releases.check_version(" v7 ") == {:ok, {"v7", 7}}
    assert Releases.check_version("v007") == {:ok, {"v7", 7}}

    for bad <- ~w(553 v v0 v-1 v+1 v55a v1234567890) do
      assert {:error, _} = Releases.check_version(bad), bad
    end
  end

  test "a sha is the full commit" do
    assert Releases.check_sha(String.upcase(@sha)) == {:ok, @sha}
    assert {:error, _} = Releases.check_sha("a1a1a1a")
    assert {:error, _} = Releases.check_sha(String.duplicate("g", 40))
    assert {:error, _} = Releases.check_sha(@sha <> "a")
  end

  test "a SHA-256 repository's commit is 64 hex; nothing between, nothing over" do
    sha256 = String.duplicate("c3", 32)
    assert Releases.check_sha(sha256) == {:ok, sha256}
    assert Releases.check_sha(String.upcase(sha256)) == {:ok, sha256}
    assert Releases.check_sha(" " <> sha256 <> "\n") == {:ok, sha256}

    for n <- [39, 41, 50, 63, 65, 80] do
      assert {:error, _} = Releases.check_sha(String.slice(String.duplicate("ab", 40), 0, n)),
             "#{n}"
    end

    assert {:error, _} = Releases.check_sha(String.duplicate("g", 64))
    assert {:error, _} = Releases.check_sha(String.duplicate("c3", 32) <> "c3")
  end

  test "the words are plain and capped" do
    assert Releases.check_body("  Shipped.\r\nTwo lines.  ") == {:ok, "Shipped.\nTwo lines."}
    assert {:error, "Say what shipped."} = Releases.check_body(" \n ")
    assert {:error, _} = Releases.check_body("a\0b")
    assert {:ok, _} = Releases.check_body(String.duplicate("x", 2000))
    assert {:error, _} = Releases.check_body(String.duplicate("x", 2001))
    # Few characters, many bytes: the byte cap holds too.
    family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
    assert String.length(String.duplicate(family, 400)) == 400
    assert {:error, _} = Releases.check_body(String.duplicate(family, 400))
    assert {:ok, _} = Releases.check_body(String.duplicate(family, 300))
    # Markup is only characters: kept as written, drawn as text.
    assert Releases.check_body("<b>hi</b>") == {:ok, "<b>hi</b>"}
  end

  test "threads are each named once and few" do
    assert Releases.check_thread_ids([3, 3, 4]) == {:ok, [3, 4]}
    assert {:error, _} = Releases.check_thread_ids([0])
    assert {:ok, _} = Releases.check_thread_ids([Rules.max_number()])
    assert {:error, _} = Releases.check_thread_ids([Rules.max_number() + 1])
    assert {:error, _} = Releases.check_thread_ids([99_999_999_999_999_999_999_999])
    assert {:error, _} = Releases.check_thread_ids(Enum.to_list(1..11))
  end

  test "times are ISO 8601 with a zone" do
    assert Releases.parse_time("2026-11-29T12:40:00Z") == {:ok, @now}
    assert Releases.parse_time("2026-11-29T07:40:00-05:00") == {:ok, @now}
    assert Releases.parse_time("2026-11-29T13:40:00+0100") == {:ok, @now}
    assert Releases.parse_time("2026-11-29 12:40Z") == {:ok, @now}
    assert Releases.parse_time("2026-11-29t12:40z") == {:ok, @now}
    assert Releases.parse_time("2026-11-29T12:40:00.250Z") == {:ok, @now + 250}
    assert Releases.parse_time("2026-11-29T12:40:00.2Z") == {:ok, @now + 200}
    assert Releases.parse_time("2024-02-29T23:59:59Z") == {:ok, 1_709_251_199_000}
    assert Releases.parse_time("1970-01-01T00:00:00Z") == {:ok, 0}

    for bad <- [
          "2026-11-29T12:40:00",
          "2026-02-30T12:40:00Z",
          "2025-02-29T12:40:00Z",
          "2026-11-29T24:00:00Z",
          "2026-11-29T12:40.5Z",
          "2026-11-29T12:40:00+15:00",
          "yesterday",
          "2026-11-29",
          "Z"
        ] do
      assert Releases.parse_time(bad) == :error, bad
    end

    assert Releases.check_time(nil, @now) == {:ok, @now}

    assert {:error, "That time is in the future."} =
             Releases.check_time("2026-11-29T13:40:00Z", @now)

    assert {:error, "That time is before 2026."} =
             Releases.check_time("2025-01-01T00:00:00Z", @now)

    assert {:error, "A time is ISO 8601" <> _} = Releases.check_time("soon", @now)
  end

  test "the live version and the unrecorded build" do
    newest = entry(553, @sha)
    # This node runs the newest entry's commit: it is live, no note.
    l = Releases.live(newest, Releases.build(@sha))
    assert l.version == "v553" and l.matches and not l.unrecorded
    # A build no entry speaks for: a deploy not written up, or a rollback.
    l = Releases.live(newest, Releases.build(@other))
    assert not l.matches and l.unrecorded
    # A build that knows no commit (dev, "unknown"): nothing claimed.
    l = Releases.live(newest, Releases.build("unknown"))
    assert l.build == nil and not l.matches and not l.unrecorded
    # No entries yet: a known build has none.
    l = Releases.live(nil, Releases.build(@sha))
    assert l.version == nil and l.unrecorded
  end

  test "a page is newest first and marks the live one" do
    member = account("member").id
    with_releases(6, @sha)
    body = list(member, nil)
    assert body =~ ~s("live":{"version":"v6")
    assert body =~ ~s("matches":true)
    assert body =~ ~s("more":null)
    # Only the first entry is live, and its thread is a chip.
    assert length(String.split(body, ~s("live":true))) == 2
    assert body =~ ~s("threads":[{"id":7,"title":"Point numbers"}])
    {v6, _} = :binary.match(body, ~s("version":"v6","sha"))
    {v5, _} = :binary.match(body, ~s("version":"v5"))
    assert v6 < v5
  end

  test "fifty a page and a cursor" do
    member = account("member").id
    with_releases(52, @other)
    first = list(member, nil)
    assert first =~ ~s("more":3)
    assert first =~ ~s("unrecorded":true)
    refute first =~ ~s("live":true)
    older = list(member, "3")
    assert older =~ ~s("more":null)
    # A later page still says what is live: the newest of all.
    assert older =~ ~s("live":{"version":"v52")
    assert older =~ ~s("version":"v2")
    refute older =~ ~s("version":"v3")
    # A cursor that is no number is the first page.
    assert list(member, "x") =~ ~s("more":3)
  end

  test "nobody without a role reads them" do
    TestStore.strict()
    TestStore.stub(:role, &Workshop.Store.role/1)
    plain = account(nil).id

    for reader <- [nil, plain] do
      assert Handler.list_json(reader, nil) == {:error, {:not_found, "Not found"}}
    end
  end

  defp with_writes(wrote) do
    test = self()

    TestStore.stub(:thread, fn
      7 -> %{id: 7, title: "Point numbers"}
      _ -> nil
    end)

    TestStore.stub(:agent_thread, fn
      7 -> %{id: 7, title: "Point numbers"}
      _ -> nil
    end)

    TestStore.stub(:put_release, fn draft ->
      wrote.(draft)

      %{
        entry(draft.number, draft.sha)
        | version: draft.version,
          body: draft.body,
          shipped_ms: draft.shipped_ms
      }
    end)

    # The deploy's card, if any, is read again to be pushed live.
    TestStore.stub(:deploy_cards, fn sha ->
      send(test, {:deploy_cards, sha})
      []
    end)

    TestStore.stub(:announce, fn said ->
      send(test, {:said, Workshop.Json.plain(elem(said, 1))})
    end)
  end

  test "the agent writes a checked draft" do
    with_releases(553, @sha)

    with_writes(fn draft ->
      assert draft.version == "v553"
      assert draft.number == 553
      assert draft.sha == @sha
      assert draft.body == "Point numbers."
      assert draft.thread_ids == [7]
      assert draft.shipped_ms == @now - 60_000
    end)

    {:ok, answer} =
      Handler.post_json(
        Workshop.Agents.deployer(),
        %{
          "version" => "v553",
          "sha" => String.upcase(@sha),
          "text" => " Point numbers. ",
          "thread_ids" => [7, 7],
          "shipped_at" => "2026-11-29T12:39:00Z"
        },
        @now
      )

    assert answer =~ ~s("live":true)
    assert_received {:said, %{"kind" => "release", "version" => "v553"}}
    assert_received {:deploy_cards, @sha}
  end

  test "a refused draft writes nothing" do
    with_releases(1, @sha)
    with_writes(fn _ -> raise "written" end)
    good = %{"version" => "v553", "sha" => @sha, "text" => "x"}

    for fields <- [
          %{good | "version" => "553"},
          Map.put(good, "thread_ids", [8]),
          Map.put(good, "thread_ids", [Rules.max_number() + 1]),
          Map.put(good, "thread_ids", nil),
          Map.put(good, "thread_ids", ["7"]),
          Map.put(good, "shipped_at", "soon"),
          Map.put(good, "shipped_at", 5),
          Map.delete(good, "text"),
          %{good | "sha" => 1},
          "not json"
        ] do
      assert {:error, {:invalid, "validation_failed", _}} =
               Handler.post_json(Workshop.Agents.deployer(), fields, @now),
             inspect(fields)
    end
  end
end
