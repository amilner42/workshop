defmodule Workshop.StoreTest do
  @moduledoc """
  The rows (`Workshop.Store`): an approval answered once (a second write
  finds no pending card), with the answerer's role as it was; a reader's
  mark that never moves back; a message read back with its author from the
  row; the roles' one-owner index.
  """
  use Workshop.DataCase, async: false

  alias Workshop.Store

  test "a card is answered once, with the role the answerer held" do
    owner = account("owner")
    thread = Store.create_thread("Cards", owner.id).id
    c = card(thread, "deploy-1")
    assert c.card.state == "pending"
    assert Store.answer(c.id, "approved", owner.id)
    refute Store.answer(c.id, "declined", owner.id)
    again = Store.message(c.id)
    assert again.card.state == "approved"
    assert again.card.answered_role == "owner"
    assert again.card.answered_by_name == owner.name
    assert is_integer(again.card.answered_ms)
    # The role stays as it was when it answered, whatever happens to it after.
    :ok = Store.set_role(owner.id, nil)
    assert Store.message(c.id).card.answered_role == "owner"
  end

  test "a reader's mark only moves forward, and unread counts others' words" do
    me = account("member")
    thread = Store.create_thread("Marks", me.id).id
    a = text(thread, nil)
    b = text(thread, nil)
    _mine = text(thread, me.id)
    :ok = Store.mark_read(me.id, thread, b.id)
    :ok = Store.mark_read(me.id, thread, a.id)
    listed = fn -> Enum.filter(Store.threads(me.id, nil, 200), &(&1.thread.id == thread)) end
    assert [%{unread: 0}] = listed.()
    text(thread, nil)
    assert [%{unread: 1}] = listed.()
  end

  test "a message keeps the role its author wrote in" do
    me = account("member")
    thread = Store.create_thread("Roles", me.id).id
    m = text(thread, me.id)
    assert m.author == %{user_id: me.id, name: me.name, role: "member"}
    :ok = Store.set_role(me.id, "owner")
    assert Store.message(m.id).author.role == "member"
  end

  test "one owner at most, by the database too" do
    a = account("owner")
    b = account(nil)
    assert_raise Postgrex.Error, fn -> Store.set_role(b.id, "owner") end
    assert Store.role(a.id) == "owner"

    assert_raise Postgrex.Error, fn ->
      Repo.query!("UPDATE users SET workshop_role = 'admin' WHERE id = $1::text::uuid", [b.id])
    end
  end
end
