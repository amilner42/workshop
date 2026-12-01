defmodule Workshop.SourceKey do
  @moduledoc """
  The caller's network address as a limiter key, for the agent API's
  per-address budget. An HMAC under a secret made fresh on each boot keeps
  the key opaque: a raw address is never stored or logged, and a counter
  is useless for recovering one after the fact.

  The address is `conn.remote_ip`, unless the host names a header its
  proxy sets (`config :workshop, client_ip_header: "fly-client-ip"`):
  exactly one such header holding a valid address is used, else the peer
  address. Name a header only when the proxy always overwrites it, or a
  caller could pick its own budget.
  """

  @secret_key {__MODULE__, :secret}

  @doc false
  def boot!, do: :persistent_term.put(@secret_key, :crypto.strong_rand_bytes(32))

  @doc "The opaque key for an address string."
  def key(source) when is_binary(source) do
    :crypto.mac(:hmac, :sha256, secret(), source) |> Base.url_encode64(padding: false)
  end

  @doc "The opaque key for a request's caller."
  def of(%Plug.Conn{} = conn) do
    header = Workshop.Config.client_ip_header()

    from_header =
      with name when is_binary(name) <- header,
           [ip] <- Plug.Conn.get_req_header(conn, name),
           {:ok, address} <- :inet.parse_address(String.to_charlist(ip)) do
        address
      else
        _ -> nil
      end

    (from_header || conn.remote_ip) |> :inet.ntoa() |> to_string() |> key()
  end

  defp secret do
    :persistent_term.get(@secret_key)
  rescue
    ArgumentError ->
      boot!()
      :persistent_term.get(@secret_key)
  end
end
