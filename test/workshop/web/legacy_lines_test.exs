defmodule Workshop.Web.LegacyLinesTest do
  @moduledoc """
  What is left of the knowledge base before docs: an old `truth` or
  `dispute` line reaches an agent as a fixed line, never its stored words
  nor anyone's authorship; an old correction thread is renamed and moved
  like any other.
  """
  use Workshop.ConnCase, async: false

  import Workshop.DoorFixtures

  test "an agent reads an old truth or dispute line as a fixed line, no words, nobody's" do
    for kind <- ["truth", "dispute"] do
      json =
        Workshop.Wire.agent_message_json(
          %{
            id: 1,
            thread_id: 2,
            kind: kind,
            author: :agent,
            body: "Withheld: the staging password is hunter2",
            replies: [],
            images: [%{id: 9}],
            card: nil,
            inserted_ms: 0
          },
          "wrong-4"
        )
        |> Jason.encode!()
        |> Jason.decode!()

      assert json["text"] == Workshop.Wire.legacy_line()
      assert json["author"] == "system"
      assert json["agent"] == nil
      assert json["file_ids"] == []
      refute Jason.encode!(json) =~ "hunter2"
    end
  end

  test "an old correction thread is renamed by a person and moved like any thread" do
    owner = account("owner")
    id = thread()

    %{rows: [[truth]]} =
      Repo.query!(
        "INSERT INTO workshop_truths (line, use_when, state, valid_from, author_kind, inserted_at) " <>
          "VALUES ('x', 'y', 'active', now(), 'seed', now()) RETURNING id",
        []
      )

    Repo.query!("UPDATE workshop_threads SET truth_id = $1 WHERE id = $2", [truth, id])

    assert person_post(owner, "/threads/#{id}/title", %{"title" => "Plain now"}) |> ok!()
    assert {:ok, _} = Workshop.Store.move_thread(id, nil, owner.id, "Moved.")
  end
end
