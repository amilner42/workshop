defmodule Workshop.ChannelTest do
  @moduledoc """
  The Workshop's channel: a role-holder joins the lobby and a thread and
  hears its messages; a guest, an account with no role, a view and a
  thread that is not there are answered what a topic with no channel is
  answered; a revoked or signed-out account's open channel leaves.
  """
  use Workshop.DataCase, async: false

  import Phoenix.ChannelTest

  @endpoint Workshop.TestEndpoint

  defp join_as(user_id, topic, extra \\ %{}) do
    Workshop.TestSocket
    |> socket("u", Map.merge(%{user_id: user_id}, extra))
    |> subscribe_and_join(Workshop.Channel, topic)
  end

  defp say_to_self, do: fn line -> send(self(), {:said, line}) end

  defp role_of(id) do
    [[role]] = Repo.query!("SELECT workshop_role FROM users WHERE id = $1::text::uuid", [id]).rows
    role
  end

  test "a role-holder joins and hears a thread's new messages, and the lobby's lines" do
    member = account("member")
    thread = Workshop.Store.create_thread("Live", member.id)
    assert {:ok, _, _} = join_as(member.id, "workshop:lobby")
    assert {:ok, _, _} = join_as(member.id, "workshop:#{thread.id}")

    m = text(thread.id, nil, "Built.")
    Workshop.Handlers.People.announce_message(thread, m, nil)
    assert_push "message", %{"id" => id, "body" => "Built.", "author" => %{"kind" => "agent"}}
    assert id == m.id

    assert_push "activity", %{
      "thread_id" => tid,
      "kind" => "text",
      "preview" => %{"agent" => true}
    }

    assert tid == thread.id
  end

  test "a reader's own lobby hears their marks move (read), and nobody else's does" do
    member = account("member")
    other = account("member")
    thread = Workshop.Store.create_thread("Marks", member.id)
    m = text(thread.id, nil, "Built.")
    assert {:ok, _, _} = join_as(member.id, "workshop:lobby")
    assert {:ok, _, _} = join_as(member.id, "workshop:#{thread.id}")

    {:ok, _} =
      Workshop.Handlers.People.read_json(member.id, "#{thread.id}", %{"message_id" => m.id})

    assert_push "read", %{"thread_ids" => [tid]}
    assert tid == thread.id
    # Only once: the thread's own channel does not carry it.
    refute_push "read", _

    {:ok, _} =
      Workshop.Handlers.People.read_json(other.id, "#{thread.id}", %{"message_id" => m.id})

    refute_push "read", _
  end

  test "a guest, an account with no role, a view and a thread that is not there are unmatched" do
    plain = account(nil)
    member = account("member")
    thread = Workshop.Store.create_thread("Hidden", member.id)
    unmatched = {:error, %{reason: "unmatched topic"}}
    assert join_as(nil, "workshop:lobby") == unmatched
    assert join_as(plain.id, "workshop:lobby") == unmatched
    assert join_as(plain.id, "workshop:#{thread.id}") == unmatched
    assert join_as(member.id, "workshop:999999") == unmatched
    assert join_as(member.id, "workshop:lobby", %{viewing: true}) == unmatched
  end

  test "a revoked member's open channel leaves at once" do
    member = account("member")
    assert {:ok, _, socket} = join_as(member.id, "workshop:lobby")
    Process.unlink(socket.channel_pid)
    ref = Process.monitor(socket.channel_pid)
    {:ok, _} = Workshop.Roles.revoke(member.name, true)
    assert_receive {:DOWN, ^ref, :process, _, _}, 2000
  end

  test "a signed-out browser's channel leaves at its next push" do
    member = account("member")
    thread = Workshop.Store.create_thread("Out", member.id)
    assert {:ok, _, socket} = join_as(member.id, "workshop:#{thread.id}")
    Process.unlink(socket.channel_pid)
    ref = Process.monitor(socket.channel_pid)
    Workshop.TestHost.sign_out(member.id)

    Workshop.Store.announce(
      {:thread, thread.id, "status", Workshop.Json.object([{"kind", "status"}])}
    )

    assert_receive {:DOWN, ^ref, :process, _, _}, 2000
    refute_received %Phoenix.Socket.Message{event: "status"}
  end

  test "the release twin in a VM with no PubSub writes the role and says so" do
    member = account("member")
    assert {:ok, _, socket} = join_as(member.id, "workshop:lobby")
    Process.unlink(socket.channel_pid)
    ref = Process.monitor(socket.channel_pid)

    assert {:ok, %{to: nil, from: "member", told: false}} =
             Workshop.Release.revoke(member.name,
               dry_run: false,
               pubsub: Workshop.PubSubNotRunning,
               say: say_to_self()
             )

    assert role_of(member.id) == nil
    assert_received {:said, line}

    assert line ==
             "#{member.name} now has no Workshop role (was the Workshop role member); role written; " <>
               "open connections re-check within a minute (run with rpc to drop them at once)"

    refute_receive {:DOWN, ^ref, :process, _, _}, 200

    assert {:ok, %{to: "owner", told: false}} =
             Workshop.Release.grant(member.name,
               role: "owner",
               dry_run: false,
               pubsub: Workshop.PubSubNotRunning,
               say: say_to_self()
             )

    assert role_of(member.id) == "owner"
  end

  test "the release twin inside a running node drops a revoked channel at once" do
    member = account("member")
    assert {:ok, _, socket} = join_as(member.id, "workshop:lobby")
    Process.unlink(socket.channel_pid)
    ref = Process.monitor(socket.channel_pid)

    assert {:ok, %{to: nil, told: true}} =
             Workshop.Release.revoke(member.name, dry_run: false, say: say_to_self())

    assert_receive {:DOWN, ^ref, :process, _, _}, 2000
    assert_received {:said, line}
    assert line =~ "; open Workshop connections told at once"
    assert Process.whereis(Workshop.TestRepo)
  end

  test "a dry run writes nothing and tells nobody; the other answers" do
    member = account("member")

    assert {:ok, %{from: "member", to: nil, told: false}} =
             Workshop.Release.revoke(String.upcase(member.name), say: say_to_self())

    assert role_of(member.id) == "member"
    assert_received {:said, "dry run: " <> rest}

    assert rest =~
             "would go from the Workshop role member to no Workshop role; dry_run: false does it"

    assert {:error, :no_such_account} =
             Workshop.Release.revoke("nobody-at-all", say: say_to_self())

    assert_received {:said, "No account is called nobody-at-all"}

    assert {:error, :bad_role} =
             Workshop.Release.grant(member.name, role: "admin", say: say_to_self())

    assert_received {:said, "The role is owner or member"}
  end

  test "a second owner is granted like the first; nothing refuses it" do
    first = account("owner")
    second = account("member")

    assert {:ok, %{from: "member", to: "owner", no_owner_left: false}} =
             Workshop.Release.grant(second.name, role: "owner", say: say_to_self())

    assert_received {:said, dry}

    assert dry ==
             "dry run: #{second.name} would go from the Workshop role member to the Workshop role owner; dry_run: false does it"

    assert {:ok, %{to: "owner"}} =
             Workshop.Release.grant(second.name,
               role: "owner",
               dry_run: false,
               pubsub: Workshop.PubSubNotRunning,
               say: say_to_self()
             )

    assert role_of(first.id) == "owner"
    assert role_of(second.id) == "owner"
    # Granting an owner owner again is no conflict.
    assert {:ok, %{from: "owner", to: "owner", no_owner_left: false}} =
             Workshop.Roles.grant(first.name, "owner", true)
  end

  test "the last owner may go, and every answer says no owner remains" do
    first = account("owner")
    second = account("owner")

    # One of two: another remains, nothing more is said.
    assert {:ok, %{no_owner_left: false}} =
             Workshop.Release.revoke(first.name,
               dry_run: false,
               pubsub: Workshop.PubSubNotRunning,
               say: say_to_self()
             )

    assert_received {:said, line}
    refute line =~ "No owner"

    # The last one, made a member: the dry run says so and writes nothing.
    assert {:ok, %{from: "owner", to: "member", no_owner_left: true}} =
             Workshop.Release.grant(second.name, role: "member", say: say_to_self())

    assert_received {:said, dry}

    assert dry ==
             "dry run: #{second.name} would go from the Workshop role owner to the Workshop role member; " <>
               "no owner would remain, and no card could be answered until one is granted; dry_run: false does it"

    assert role_of(second.id) == "owner"

    # Revoked: done, and said.
    assert {:ok, %{to: nil, no_owner_left: true}} =
             Workshop.Release.revoke(second.name,
               dry_run: false,
               pubsub: Workshop.PubSubNotRunning,
               say: say_to_self()
             )

    assert role_of(second.id) == nil
    assert_received {:said, done}
    assert done =~ "now has no Workshop role (was the Workshop role owner); role written;"
    assert done =~ ". No owner remains: no card can be answered until one is granted"

    # A member's change with no owner at all says nothing of owners.
    member = account("member")

    assert {:ok, %{no_owner_left: false}} =
             Workshop.Release.revoke(member.name, say: say_to_self())
  end

  test "telling open channels without PubSub answers false and raises nothing" do
    refute Workshop.Roles.tell_role_changed("00000000-0000-0000-0000-000000000000", Nope)
    assert Workshop.Roles.tell_role_changed("00000000-0000-0000-0000-000000000000")
  end
end
