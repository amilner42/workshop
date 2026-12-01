defmodule Workshop.Roles do
  @moduledoc """
  Who holds the Workshop (`users.workshop_role`, docs/workshop.md, "Who
  can see it"): one owner at most (the one whose tap approves a card) and
  any number of members. No door and no page grants a role; only the
  operator tasks do (`mix workshop.grant`, `Workshop.Release.grant/2`).
  """

  alias Workshop.{Config, Store}

  @doc """
  Give an account by username (any case, as the host's
  `users.name`) the role "owner" or "member"
  (`write?` false: only say what would change). Answers
  `{:ok, %{username, from, to, told}}` or
  `{:error, :no_such_account | :bad_role | {:owner_taken, name}}`; `told`
  is `tell_role_changed/2`'s answer (false on a dry run). `opts`:
  `pubsub` (default the configured one), for a VM without it.
  """
  def grant(username, role, write?, opts \\ [])

  def grant(username, "owner", write?, opts) do
    # One owner at most (a unique index holds it too): the one whose tap
    # approves. Another account holding it is refused, by name.
    case Store.other_owner(username) do
      nil -> set_role(username, "owner", write?, opts)
      other -> {:error, {:owner_taken, other}}
    end
  end

  def grant(username, "member", write?, opts), do: set_role(username, "member", write?, opts)
  def grant(_username, _role, _write?, _opts), do: {:error, :bad_role}

  @doc "Take an account's role away (`write?` false: a dry run). `opts` as `grant/4`."
  def revoke(username, write?, opts \\ []), do: set_role(username, nil, write?, opts)

  defp set_role(username, role, write?, opts) when is_binary(username) do
    case Store.find_user(username) do
      {id, name, from} ->
        told =
          if write? do
            :ok = Store.set_role(id, role)
            tell_role_changed(id, Keyword.get_lazy(opts, :pubsub, &Config.pubsub/0))
          else
            false
          end

        {:ok, %{username: name, from: from, to: role, told: told}}

      _ ->
        {:error, :no_such_account}
    end
  end

  @doc """
  Take an account's role by its id and tell its open channels (for a
  host's own admin action). Safe to call for an account with no role.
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
