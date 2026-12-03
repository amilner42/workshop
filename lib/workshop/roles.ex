defmodule Workshop.Roles do
  @moduledoc """
  Who holds the Workshop (`users.workshop_role`, docs/workshop.md, "Who
  can see it"): any number of owners (each one's tap approves a card),
  unless the host kept v1's one-owner index (docs/host.md, "Keeping one
  owner"): then one owner at most, and a second owner's grant answers
  `{:error, :one_owner_index}`; and any number of members. No door and no page grants a role; only the
  operator tasks do (`mix workshop.grant`, `Workshop.Release.grant/2`).

  An app that wants a single owner grants one. Nothing stops the last
  owner being revoked or made a member (an operator may need exactly
  that), but the answer says so (`no_owner_left`): with no owner, no card
  can be answered.
  """

  alias Workshop.{Config, Store}

  @doc """
  Give an account by username (any case, as the host's
  `users.name`) the role "owner" or "member"
  (`write?` false: only say what would change). Answers
  `{:ok, %{username, from, to, told, no_owner_left}}` or
  `{:error, :no_such_account | :bad_role | :one_owner_index}` (the last:
  a second owner while the host keeps v1's one-owner index; nothing
  written; `Workshop.Release.one_owner_sentence/0` says it); `told` is
  `tell_role_changed/2`'s answer (false on a dry run); `no_owner_left` is
  true when this change leaves (or, on a dry run, would leave) the
  Workshop with no owner. `opts`: `pubsub` (default the configured one),
  for a VM without it.
  """
  def grant(username, role, write?, opts \\ [])

  def grant(username, role, write?, opts) when role in ["owner", "member"],
    do: set_role(username, role, write?, opts)

  def grant(_username, _role, _write?, _opts), do: {:error, :bad_role}

  @doc "Take an account's role away (`write?` false: a dry run). `opts` as `grant/4`."
  def revoke(username, write?, opts \\ []), do: set_role(username, nil, write?, opts)

  defp set_role(username, role, write?, opts) when is_binary(username) do
    case Store.find_user(username) do
      {id, name, from} ->
        # The last owner leaving: allowed, and said.
        no_owner_left = from == "owner" and role != "owner" and Store.owners_other_than(id) == 0

        # A host that kept v1's one-owner index allows one owner at most:
        # a second is refused here, as a sentence, dry run or not.
        second_owner? =
          role == "owner" and from != "owner" and Store.owners_other_than(id) > 0 and
            Store.one_owner_index?()

        cond do
          second_owner? ->
            {:error, :one_owner_index}

          not write? ->
            {:ok,
             %{username: name, from: from, to: role, told: false, no_owner_left: no_owner_left}}

          true ->
            case Store.set_role(id, role) do
              :ok ->
                told = tell_role_changed(id, Keyword.get_lazy(opts, :pubsub, &Config.pubsub/0))

                {:ok,
                 %{username: name, from: from, to: role, told: told, no_owner_left: no_owner_left}}

              {:error, :one_owner_index} ->
                {:error, :one_owner_index}
            end
        end

      _ ->
        {:error, :no_such_account}
    end
  end

  @doc """
  Take an account's role by its id and tell its open channels (for a
  host's own admin action). Safe to call for an account with no role.
  It may take the last owner's role, as `revoke/3` may; it does not say
  so (ask `Store.owners_other_than/1` first if that matters).
  """
  def revoke_id(user_id) when is_binary(user_id) do
    :ok = Store.set_role(user_id, nil)
    tell_role_changed(user_id)
    :ok
  end

  @doc """
  Have every open Workshop channel of the account, on every node of the
  cluster, ask the rule again now (`workshop_role:<id>`). Answers whether
  it could: false in a VM where `pubsub` is not running (a release
  `eval`: no application started, no node of the cluster), where the
  channels find the change on their own next check, within a minute.
  Never raises for that: the role is already written.
  """
  def tell_role_changed(user_id, pubsub \\ nil) when is_binary(user_id) do
    pubsub = pubsub || Application.get_env(:workshop, :pubsub)

    if pubsub && Process.whereis(pubsub) do
      :ok = Phoenix.PubSub.broadcast(pubsub, "workshop_role:" <> user_id, :workshop_role_changed)
      true
    else
      false
    end
  end
end
