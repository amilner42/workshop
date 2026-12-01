defmodule Workshop.ArchiveRulesTest do
  @moduledoc """
  The Workshop's archived threads (docs/workshop.md, "The list"), on
  stubbed IO: the archived list is its own page (the archived threads only,
  no pins); un-archiving is for whoever may archive (the thread's maker or
  the owner) and is said on the lobby; "Show archived" lists both
  together with the owner's pins first; nobody without a role reaches
  either.
  """
  use Workshop.DataCase, async: false

  alias Workshop.Handlers.People
  alias Workshop.TestStore

  setup do
    %{
      owner: account("owner").id,
      maker: account("member").id,
      other: account("member").id,
      plain: account(nil).id
    }
  end

  defp old(maker) do
    %{
      id: 7,
      title: "Old talk",
      archived: true,
      last_message_ms: 1000,
      last_message_id: 40,
      status: nil,
      inserted_ms: 1000,
      created_by: maker
    }
  end

  defp strict do
    TestStore.strict()
    TestStore.stub(:role, &Workshop.Store.role/1)
    TestStore.stub(:role_holders, fn -> [] end)
  end

  # Threads 1..35 archived, newest first; thread 7 made by the maker; 3 holds a pending card.
  defp with_archive(c) do
    strict()
    test = self()

    all =
      Enum.map(35..1//-1, fn id ->
        %{
          thread: %{old(c.maker) | id: id},
          unread: 0,
          pending: id == 3,
          order_us: id * 10,
          preview: nil
        }
      end)

    TestStore.stub(:threads, fn reader, before, limit, [archived: true] ->
      assert reader != nil

      all
      |> Enum.filter(fn l ->
        case before do
          {us, _} -> l.order_us < us
          nil -> true
        end
      end)
      |> Enum.take(limit)
    end)

    TestStore.stub(:thread, fn id -> if id == 7, do: old(c.maker) end)
    TestStore.stub(:unarchive_thread, fn 7 -> :ok end)
    TestStore.stub(:announce, fn said -> send(test, {:said, said}) end)
  end

  test "the archived list is a page of its own", c do
    with_archive(c)
    {:ok, body} = People.archived_json(c.maker, nil, 0)
    assert body =~ ~s("archived":true)
    assert body =~ ~s("more":"60_6")
    assert length(String.split(body, ~s("title":"Old talk"))) == 31
    # A member is never asked for anything: no "Needs you".
    refute body =~ ~s("needs_you":true)
    {:ok, next} = People.archived_json(c.maker, "60_6", 0)
    assert next =~ ~s("more":null)
    assert length(String.split(next, ~s("title":"Old talk"))) == 6
    # The owner's: a card waiting in an archived thread still needs them.
    {:ok, owner} = People.archived_json(c.owner, "60_6", 0)
    assert owner =~ ~s("needs_you":true)
  end

  test "whoever may archive may unarchive", c do
    with_archive(c)
    {:ok, body} = People.unarchive_json(c.maker, "7", 0)
    assert body =~ ~s("archived":false)
    assert_received {:said, {:lobby, payload}}
    assert Jason.encode!(payload) == ~s({"thread_id":7,"kind":"unarchived"})
    assert {:ok, _} = People.unarchive_json(c.owner, "7", 0)
    # Another member, who did not make it: not there.
    assert People.unarchive_json(c.other, "7", 0) == {:error, {:not_found, "Not found"}}
    assert People.unarchive_json(c.owner, "8", 0) == {:error, {:not_found, "Not found"}}
  end

  # Show archived: threads 1..35, the odd ones archived, newest first;
  # thread 30's card waits for the owner.
  defp with_both(c) do
    strict()

    listed = fn id ->
      %{
        thread: %{old(c.maker) | id: id, title: "T#{id}", archived: rem(id, 2) == 1},
        unread: 0,
        pending: id == 30,
        order_us: id * 10,
        preview: nil
      }
    end

    all = Enum.map(35..1//-1, listed)

    TestStore.stub(:threads, fn reader, before, limit, [archived: :all] ->
      assert reader != nil

      all
      |> Enum.filter(fn l ->
        case before do
          {us, _} -> l.order_us < us
          nil -> true
        end
      end)
      |> Enum.take(limit)
    end)

    TestStore.stub(:pending_threads, fn _ -> [listed.(30)] end)
  end

  defp titles(body) do
    body |> Jason.decode!() |> Map.fetch!("threads") |> Enum.map(& &1["title"])
  end

  test "show archived lists open and archived together", c do
    with_both(c)
    {:ok, body} = People.all_json(c.maker, nil, 0)
    assert body =~ ~s("archived":"all")
    assert titles(body) == Enum.map(35..6//-1, &"T#{&1}")
    assert body =~ ~s("archived":true)
    assert body =~ ~s("archived":false)
    assert body =~ ~s("more":"60_6")
    {:ok, next} = People.all_json(c.maker, "60_6", 0)
    assert titles(next) == ~w(T5 T4 T3 T2 T1)
    assert next =~ ~s("more":null)
    # The owner: the card waiting first, and only once.
    {:ok, owner} = People.all_json(c.owner, nil, 0)
    shown = titles(owner)
    assert hd(shown) == "T30"
    assert Enum.count(shown, &(&1 == "T30")) == 1
    assert length(shown) == 30
    assert owner =~ ~s("more":"60_6")
    # No pins on a later page.
    {:ok, later} = People.all_json(c.owner, "60_6", 0)
    assert titles(later) == ~w(T5 T4 T3 T2 T1)
  end

  test "nobody without a role sees or unarchives", c do
    strict()

    for reader <- [nil, c.plain] do
      assert People.archived_json(reader, nil, 0) == {:error, {:not_found, "Not found"}}
      assert People.all_json(reader, nil, 0) == {:error, {:not_found, "Not found"}}
      assert People.unarchive_json(reader, "7", 0) == {:error, {:not_found, "Not found"}}
    end
  end
end
