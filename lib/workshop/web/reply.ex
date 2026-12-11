defmodule Workshop.Web.Reply do
  @moduledoc false
  # How every Workshop door writes its answer: JSON, `private, no-store`,
  # the envelope's status; an image with the strict headers.

  import Plug.Conn

  def reply(conn, {:ok, json}) when is_binary(json) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(200, json)
  end

  def reply(conn, {:error, error}), do: error(conn, error)

  def error(conn, error) do
    {status, body} = Workshop.Json.error(error)

    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(status, body)
  end

  @doc "A refusal before the controller (with `retry-after` when it says): written and halted."
  def refuse(conn, error), do: conn |> retry_after(error) |> error(error) |> halt()

  defp retry_after(conn, error) do
    case Workshop.Json.retry_after_s(error) do
      nil -> conn
      s -> put_resp_header(conn, "retry-after", Integer.to_string(s))
    end
  end

  @doc """
  An image as the Workshop serves it: its sniffed type only, inline, kept
  by the reader's own browser alone (`private`: never a shared cache) for
  good, since a file never changes under its id; never sniffed by the
  browser into something else.
  """
  def send_image(conn, {:ok, %{id: id, content_type: type, bytes: bytes}}) do
    conn
    # A file never changes under its id: a reader's own browser keeps it
    # (never a shared cache: private), so a reload costs no reads.
    |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("content-disposition", "inline; filename=\"image-#{id}\"")
    |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
    |> put_resp_content_type(type, nil)
    |> send_resp(200, bytes)
  end

  def send_image(conn, {:error, error}), do: error(conn, error)

  @doc "The uploads, in order; anything that is not an upload is dropped."
  def upload_list(list) when is_list(list), do: for(%Plug.Upload{} = u <- list, do: u)
  def upload_list(%Plug.Upload{} = one), do: [one]

  def upload_list(%{} = indexed) do
    indexed |> Enum.sort_by(fn {k, _} -> k end) |> Enum.map(fn {_, v} -> v end) |> upload_list()
  end

  def upload_list(_), do: []

  def string(value) when is_binary(value), do: value
  def string(_), do: ""

  @doc "A non-empty string, else nil."
  def opt_string(value) when is_binary(value) and value != "", do: value
  def opt_string(_), do: nil

  def now, do: System.system_time(:millisecond)
end
