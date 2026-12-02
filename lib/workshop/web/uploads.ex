defmodule Workshop.Web.Uploads do
  @moduledoc """
  Before a Workshop upload's body is read (after the door, before
  `Workshop.Web.Body`): a multipart request spends one of the account's
  minute of uploads (`Workshop.Handlers.People.upload_admit/1`, 429 past
  it) and takes one of the node's upload slots (`Workshop.UploadSlots`:
  two per account, four per node; 429 with a sentence when none is
  free). The slot is given back when the answer is sent, whatever it is,
  and by the slot's monitor if the request dies first. Anything that is
  not multipart passes untouched.

  With `agent: true` (the agent's pipeline, after the token's door): no
  session to ask, as the token is the door and its minute is already
  spent; the deployer takes its slots under one key of its own
  (`"workshop-agent"`), each builder under its own
  (`"workshop-agent:<id>"`), with the same two-at-once and the node's
  four: a builder never holds the deployer's slots.
  """

  @behaviour Plug

  import Plug.Conn

  alias Workshop.UploadSlots

  @agent_key "workshop-agent"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    cond do
      not multipart?(conn) -> conn
      Keyword.get(opts, :agent, false) -> hold(conn, agent_key(conn.private[:workshop_agent]))
      true -> gate(conn)
    end
  end

  defp agent_key(%{kind: "builder", id: id}), do: @agent_key <> ":" <> Integer.to_string(id)
  defp agent_key(_deployer), do: @agent_key

  defp multipart?(conn) do
    conn.method in ["POST", "PUT", "PATCH"] and
      Enum.any?(get_req_header(conn, "content-type"), &String.starts_with?(&1, "multipart/"))
  end

  defp gate(conn) do
    case Workshop.Handlers.People.upload_admit(Workshop.Config.host().reader(conn)) do
      {:ok, user_id} -> hold(conn, user_id)
      {:error, {:not_found, _}} -> Workshop.Web.Door.unknown!(conn)
      {:error, error} -> refuse(conn, error)
    end
  end

  # One of the holder's slots, given back (and the files removed) when the
  # answer is sent.
  defp hold(conn, holder) do
    case UploadSlots.acquire(holder) do
      {:ok, ref} ->
        conn
        |> put_private(:workshop_upload_slot, ref)
        |> register_before_send(fn conn ->
          drop_uploads(conn)
          UploadSlots.release(ref)
          conn
        end)

      {:busy, _} ->
        refuse(conn, Workshop.Handlers.People.upload_busy())
    end
  end

  defp refuse(conn, error), do: Workshop.Web.Reply.refuse(conn, error)

  @doc """
  A request that will not reach its answer through this plug's callback
  (its body's parse raised): its slot back and its files gone, now.
  Releasing twice is harmless.
  """
  def abandon(conn) do
    drop_uploads(conn)

    case conn.private[:workshop_upload_slot] do
      nil -> :ok
      ref -> UploadSlots.release(ref)
    end
  end

  @doc """
  Removes the request's upload temp files. `Plug.Upload` deletes them only
  when the process that made them exits, and on a keep-alive connection
  that process may be the connection's: every file found in the params
  goes, and so does every file this process still owns (a parse that
  failed halfway leaves files no param names).
  """
  def drop_uploads(conn) do
    # Plug's own delete first, so its table forgets them too.
    owned_upload_paths() |> Enum.each(&Plug.Upload.delete/1)

    [conn.body_params, conn.params]
    |> Enum.flat_map(&uploads/1)
    |> Enum.uniq()
    |> Enum.each(&File.rm/1)

    :ok
  end

  defp uploads(%Plug.Upload{path: path}) when is_binary(path), do: [path]
  defp uploads(%Plug.Conn.Unfetched{}), do: []
  defp uploads(%_{}), do: []
  defp uploads(map) when is_map(map), do: Enum.flat_map(map, fn {_, v} -> uploads(v) end)
  defp uploads(list) when is_list(list), do: Enum.flat_map(list, &uploads/1)
  defp uploads(_), do: []

  # Plug.Upload's own table of the files each process made.
  defp owned_upload_paths do
    Plug.Upload.Path
    |> :ets.lookup(self())
    |> Enum.map(fn {_pid, path} -> path end)
  rescue
    ArgumentError -> []
  end
end
