defmodule Workshop.Agents do
  @moduledoc """
  The Workshop's agents (docs/workshop.md, "Agents"): who a bearer token on
  the agent API is, and the operator's minting and revoking.

  Two kinds:

    * **the deployer**: the host's configured token (`WORKSHOP_AGENT_TOKEN`).
      It has no row and no person; it signs as "Agent". It may do
      everything the agent API offers: read every thread, write in any,
      post and check cards, spend and withdraw them, record releases.
    * **a builder**: minted by an operator for one person who holds a
      Workshop role (one unrevoked builder a person). It owns the threads
      that person starts from then on, hears only those, and may write and
      set the status only there; it may read every thread an agent may
      read. It never posts, checks, spends or withdraws a card, and never
      records a release: the server refuses it (403). It hands its work to
      the deployer with a handover.

  A builder is active while it is not revoked and its person holds a role.
  Its token is random (32 bytes, `wsa_` and base64url), shown once when it
  is minted, and stored only as its sha256 (`workshop_agents.token_hash`);
  a presented token is hashed and its row's hash compared in constant time.

  Minting and revoking are operator tasks (`Workshop.Release.mint_agent/2`,
  `Workshop.Release.revoke_agent/2`, `mix workshop.agent`): a dry run unless
  asked to write, like granting a role.
  """

  alias Workshop.Store

  @prefix "wsa_"
  @token_bytes 32

  @doc "What a minted token starts with."
  def prefix, do: @prefix

  @doc "The deployer: the host's configured token."
  def deployer, do: %{kind: "deployer", id: nil, name: Store.agent_label(), user_id: nil}

  @doc "Whether the principal is the deployer."
  def deployer?(%{kind: "deployer"}), do: true
  def deployer?(_), do: false

  @doc "A fresh token: `wsa_` and 32 random bytes as base64url, 47 characters."
  def new_token,
    do: @prefix <> Base.url_encode64(:crypto.strong_rand_bytes(@token_bytes), padding: false)

  @doc "Whether a presented token has a minted token's shape (only those are looked up)."
  def minted_shape?(token) when is_binary(token) do
    byte_size(token) == 47 and String.starts_with?(token, @prefix) and
      match?(
        {:ok, <<_::binary-size(@token_bytes)>>},
        Base.url_decode64(rest(token), padding: false)
      )
  end

  def minted_shape?(_), do: false

  defp rest(@prefix <> rest), do: rest

  @doc "What is stored of a token: its sha256."
  def hash(token) when is_binary(token), do: :crypto.hash(:sha256, token)

  @doc """
  The active builder a presented token names, or nil. `lookup` finds an
  active agent by the token's hash (`Workshop.Store.agent_by_token_hash/1`);
  `equal` compares in constant time (`Plug.Crypto.secure_compare/2`). A
  token of any other shape is never looked up.
  """
  def builder_for(token, lookup, equal) do
    if minted_shape?(token) do
      hashed = hash(token)

      case lookup.(hashed) do
        %{kind: "builder", token_hash: stored} = agent when is_binary(stored) ->
          if equal.(stored, hashed), do: Map.delete(agent, :token_hash)

        _ ->
          nil
      end
    end
  end

  @doc """
  Mint a builder for the account `username` names (any case) (`write?`
  false: only say what would happen). The account must hold a Workshop
  role and have no unrevoked agent. A builder has no name of its own: it
  is shown as "<its person's username now>'s agent"
  (`Workshop.Store.builder_name/1`), so it follows a rename and cannot pass
  for the deployer ("Agent") or for anyone else.

  `{:ok, %{username, name, id, token}}` (`token` and `id` nil on a dry run;
  `token` is shown this once and never again) or `{:error,
  :no_such_account | :no_role | :has_agent}`.
  """
  def mint(username, write?) when is_binary(username) do
    with {:ok, {user_id, username}} <- holder(username),
         :ok <- no_agent(user_id) do
      if write? do
        token = new_token()

        case Store.insert_agent(user_id, "builder", hash(token)) do
          {:ok, agent} ->
            {:ok, %{username: username, name: agent.name, id: agent.id, token: token}}

          {:error, :person_has_one} ->
            {:error, :has_agent}
        end
      else
        {:ok, %{username: username, name: Store.builder_name(username), id: nil, token: nil}}
      end
    end
  end

  defp holder(username) do
    case Store.find_user(username) do
      {id, name, role} when role in ["owner", "member"] -> {:ok, {id, name}}
      {_, _, _} -> {:error, :no_role}
      nil -> {:error, :no_such_account}
    end
  end

  defp no_agent(user_id) do
    if Store.unrevoked_agent(user_id), do: {:error, :has_agent}, else: :ok
  end

  @doc """
  Revoke the unrevoked agent of the account `username` names (`write?`
  false: a dry run). Its token stops at once (every request asks again);
  its threads are the deployer's from then on. `{:ok, %{username, name,
  id, threads}}` or `{:error, :no_such_account | :no_agent}`.
  """
  def revoke(username, write?) when is_binary(username) do
    with {id, username, _role} <- Store.find_user(username) || {:error, :no_such_account},
         %{} = agent <- Store.unrevoked_agent(id) || {:error, :no_agent} do
      if write?, do: Store.revoke_agent(agent.id)

      {:ok,
       %{
         username: username,
         name: agent.name,
         id: agent.id,
         threads: Store.agent_thread_count(agent.id)
       }}
    end
  end
end
