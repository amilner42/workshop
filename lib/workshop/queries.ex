defmodule Workshop.Queries do
  @moduledoc """
  Saved queries' rules (docs/workshop.md, "Queries"): a name (immutable,
  `^[a-z][a-z0-9-]{0,39}$`), a one-line description, the SQL (10,000
  characters at most), a why on every version; and how a run is bounded.
  Versions, whys and actors work as docs' do (`Workshop.Docs`).
  """

  alias Workshop.Docs

  @name ~r/^[a-z][a-z0-9-]{0,39}$/

  def max_sql, do: 10_000
  def max_description, do: 280
  def page, do: 100
  def history_page, do: 50

  @doc "Rows a run answers at most (one more is fetched, to know it was cut)."
  def max_rows, do: 1_000

  @doc "The encoded result's size at most, in bytes."
  def max_result_bytes, do: 1_000_000

  @doc "One cell's text at most, in characters (cut with an ellipsis past it)."
  def max_cell, do: 2_000

  @doc "How long a result, and an error, is kept and shared (ms)."
  def ok_ttl_ms, do: 60_000
  def error_ttl_ms, do: 10_000

  @doc """
  A caller's budget a minute, for runs that really run (a cached answer
  costs nothing): 60 runs and 20 s of running time; and fresh runs (Run
  again) 10 a minute.
  """
  def runs_per_minute, do: 60
  def run_ms_per_minute, do: 20_000
  def fresh_per_minute, do: 10

  @doc "The note on every agent answer that carries a query's text or rows: docs' own."
  def note, do: Docs.note()

  def name?(name), do: is_binary(name) and Regex.match?(@name, name)

  def check_name(name) when is_binary(name) do
    if name?(name),
      do: {:ok, name},
      else:
        {:error,
         "A name is lowercase letters, digits and hyphens, starting with a letter, 40 at most."}
  end

  def check_name(_), do: {:error, "A query needs a name."}

  def check_description(raw) when is_binary(raw),
    do: Docs.check_tag_description(raw) |> relabel()

  def check_description(_), do: {:error, "A query needs a description: what it answers."}

  defp relabel({:error, sentence}),
    do: {:error, String.replace(sentence, "A description", "A query's description")}

  defp relabel(ok), do: ok

  def check_sql(raw) when is_binary(raw) do
    sql = raw |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") |> String.trim()

    cond do
      sql == "" -> {:error, "A query needs its SQL."}
      not String.valid?(sql) or String.contains?(sql, <<0>>) -> {:error, "Plain text only."}
      String.length(sql) > max_sql() -> {:error, "A query is 10,000 characters at most."}
      not query_start?(sql) -> {:error, not_a_query()}
      true -> {:ok, sql}
    end
  end

  def check_sql(_), do: {:error, "A query needs its SQL."}

  @doc "What a saved SQL that does not start as a query is told."
  def not_a_query,
    do: "A saved query reads: it starts with SELECT, WITH, VALUES, TABLE or a parenthesis."

  @doc """
  Whether SQL starts as a query: its first word, after whitespace and
  comments (`--` lines, `/* */` blocks, nested as Postgres nests them),
  is SELECT, WITH, VALUES or TABLE, or it starts with a parenthesis.
  Checked before anything reaches the database, so a write is never even
  prepared (analysing one locks its table).
  """
  def query_start?(sql) when is_binary(sql) do
    rest = skip_comments(sql)
    Regex.match?(~r/\A(\(|(select|with|values|table)(?![a-z0-9_$]))/i, rest)
  end

  defp skip_comments(sql) do
    case String.trim_leading(sql) do
      # Postgres ends a line comment at a newline or a carriage return.
      "--" <> rest ->
        case String.split(rest, ["\n", "\r"], parts: 2) do
          [_, after_line] -> skip_comments(after_line)
          _ -> ""
        end

      "/*" <> rest ->
        rest |> skip_block(1) |> skip_comments()

      other ->
        other
    end
  end

  defp skip_block(rest, 0), do: rest
  defp skip_block("", _), do: ""
  defp skip_block("*/" <> rest, depth), do: skip_block(rest, depth - 1)
  defp skip_block("/*" <> rest, depth), do: skip_block(rest, depth + 1)
  defp skip_block(<<_::utf8, rest::binary>>, depth), do: skip_block(rest, depth)
  defp skip_block(<<_, rest::binary>>, depth), do: skip_block(rest, depth)

  def check_why(raw), do: Docs.check_why(raw)

  @doc "The saved SQL as it is sent: trimmed, a trailing semicolon dropped."
  def body(sql), do: sql |> String.trim() |> String.trim_trailing(";") |> String.trim_trailing()

  @doc "A fresh name for one run's wrapper: 16 hex characters, so saved SQL cannot name it."
  def fresh_tag, do: Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  @doc """
  The statement a run sends, after the saved SQL has been prepared on its
  own (`Workshop.Queries.Runner`): SQL that parses alone as one statement
  has its parentheses balanced outside literals and comments, so it cannot
  close the wrapper; and every name the wrapper uses carries `tag`, fresh
  each run, so nothing inside can name them.

  The saved SQL is a subquery (any query: `SELECT`, `WITH`, `VALUES`,
  `TABLE`; anything else, a write, DDL, `COPY`, is a syntax error), at
  most one row past the cap, each row turned into its JSON text by the
  database (`row_to_json`: names and order kept, duplicates too; one text
  column, so no type the driver cannot read ever reaches it). The database
  then counts the bytes: a running total of the rows' text, and only rows
  while it is within `max_result_bytes/0` are sent; the first row past it
  is sent as null with the cut column true, so the app knows the result
  was cut and never receives more than the cap. The newline before the
  closing parenthesis ends a trailing `--` comment.
  """
  def wrapped(sql, tag) do
    cap = max_result_bytes()

    wrapper_prefix(tag) <>
      body(sql) <>
      "\n) AS q_#{tag} LIMIT #{max_rows() + 1}) x_#{tag}) w_#{tag} WHERE w_#{tag}.n_#{tag} - w_#{tag}.l_#{tag} <= #{cap}"
  end

  @doc "The part of the wrapper before the saved SQL (positions in errors count from after it)."
  def wrapper_prefix(tag) do
    cap = max_result_bytes()
    {w, x, j, n, l} = {"w_" <> tag, "x_" <> tag, "j_" <> tag, "n_" <> tag, "l_" <> tag}

    "SELECT CASE WHEN #{w}.#{n} <= #{cap} THEN #{w}.#{j} END, #{w}.#{n} > #{cap} FROM (" <>
      "SELECT #{x}.#{j}, sum(octet_length(#{x}.#{j})) OVER (ROWS UNBOUNDED PRECEDING) AS #{n}, " <>
      "octet_length(#{x}.#{j}) AS #{l} FROM (" <>
      "SELECT row_to_json(q_#{tag})::text AS #{j} FROM (\n"
  end

  @doc "The statement timeout a run gets, in ms: the host's, never above 5 s nor below 100 ms."
  def timeout_ms do
    Application.get_env(:workshop, :query_timeout_ms, 5_000)
    |> case do
      n when is_integer(n) -> n |> max(100) |> min(5_000)
      _ -> 5_000
    end
  end

  @doc "How many runs this node holds at once: the host's, 1 to 4 (default 2)."
  def concurrency do
    Application.get_env(:workshop, :query_concurrency, 2)
    |> case do
      n when is_integer(n) -> n |> max(1) |> min(4)
      _ -> 2
    end
  end

  @doc """
  The repo a run uses: the host's `query_repo` (a repo connected as a
  database role of the host's choosing, docs/host.md, "Fencing queries"),
  else the Workshop's own `repo`.
  """
  def repo do
    case Application.get_env(:workshop, :query_repo) do
      nil -> Workshop.Config.repo()
      repo when is_atom(repo) -> repo
    end
  end
end
