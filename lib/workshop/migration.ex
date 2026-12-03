defmodule Workshop.Migration do
  @moduledoc """
  The Workshop's tables, by version, run from a migration of the host's
  (docs/host.md, "The migration"):

      defmodule MyApp.Repo.Migrations.AddWorkshop do
        use Ecto.Migration

        def up, do: Workshop.Migration.up(version: 8)

        # Never reverse the Workshop over data people wrote.
        def down, do: :ok
      end

  A host whose database already holds the Workshop's tables, made by its
  own migrations before this library, adopts them first (docs/host.md,
  "Adopting tables you already have"):

      def up do
        Workshop.Migration.adopt()
        Workshop.Migration.up(version: 8)
      end

      def down, do: :ok

  A later release of the library that adds a version is adopted with a new
  host migration calling `up(version: N)`.

    * **v1**: `users.workshop_role` (with its check and the one-owner
      index), `workshop_threads`, `workshop_messages`, `workshop_files`,
      `workshop_reads`, `workshop_releases`.
    * **v2**: any number of owners: v1's one-owner index dropped
      (`Workshop.Migrations.V2`; `down` makes it again only while at most
      one account is an owner, and raises otherwise).
    * **v3**: asides, tags and reactions (`Workshop.Migrations.V3`):
      `workshop_messages.aside`, `workshop_tags`, `workshop_reactions`.
    * **v4**: thread names (`Workshop.Migrations.V4`):
      `workshop_threads.named`, whether a person named the thread.
    * **v5**: several agents (`Workshop.Migrations.V5`): `workshop_agents`,
      the owning agent of a thread (`workshop_threads.agent_id`), the
      writing agent of a message (`workshop_messages.agent_id`) and a
      handover's ref (`workshop_messages.handover_ref`).
    * **v6**: reaction notes (`Workshop.Migrations.V6`):
      `workshop_reads.reactions_seen_at`.
    * **v7**: my agent (`Workshop.Migrations.V7`): presence, a person's
      routing choice, members' requests, the agent events behind the
      owners' bells, whom a person's message was routed to, and a thread's
      moves.
    * **v8**: personal pins (`Workshop.Migrations.V8`): `workshop_pins`.

  The version reached is recorded as the comment on `workshop_threads`, so
  `up/1` runs only the versions not yet there and `down/1` only those that
  are. Expand-only: a version adds tables, columns and indexes, or relaxes
  a rule old code tolerates (v2 drops a uniqueness index); it never
  rewrites data or drops a table or column an earlier one made.

  **Safe by default.** Every statement runs in the host migration's
  transaction, after `SET LOCAL lock_timeout` (`lock_timeout:`, default
  `"5s"`): a lock that cannot be had in time fails the whole migration and
  nothing is half-applied. `down/1` refuses, changing nothing, to drop a
  table that holds rows or a column that holds values, unless the caller
  passes `drop_data: true`. `up/1` refuses tables made before the library
  until `adopt/1` has checked their shape. Nothing here writes a row of
  any table but the Workshop's own.

  The tables are in the `public` schema.
  """

  use Ecto.Migration

  alias Workshop.Migration.Shape

  @current 8

  defmodule DataError do
    @moduledoc "`down/1` refused: it would delete data. Nothing was changed."
    defexception [:message]
  end

  defmodule ShapeError do
    @moduledoc """
    `adopt/1` refused (the tables are not v1's), or `up/1` refused (the
    tables are there with no version: adopt them first). Nothing was
    changed.
    """
    defexception [:message]
  end

  @doc "The newest version this release of the library knows."
  def current_version, do: @current

  @doc """
  Bring the tables up to `version` (default: the newest).

  Options: `version:`; `lock_timeout:` (default `"5s"`; a Postgres
  interval such as `"500ms"` or `"1min"`, or an integer of milliseconds;
  `"0"` waits forever), set with `SET LOCAL` before the first statement.

  Raises `Workshop.Migration.ShapeError`, changing nothing, when the
  Workshop's tables are already there with no version recorded: they were
  made before the library, and `adopt/1` checks them first.
  """
  def up(opts \\ []) do
    to = Keyword.get(opts, :version, @current)
    timeout = lock_timeout!(opts)
    settle()

    case state() do
      :unversioned ->
        raise ShapeError,
              "Workshop.Migration.up/1 refused: the Workshop's tables are here with no " <>
                "version recorded (made before the library), so nothing was changed. " <>
                "Call Workshop.Migration.adopt() first: it checks they are version 1's " <>
                "shape and records it (docs/host.md, \"Adopting tables you already have\")."

      _ ->
        from = migrated_version()

        if from < to do
          transactional!("up/1")
          set_lock_timeout(timeout)

          for v <- (from + 1)..to//1 do
            # v1's one-owner index is left out when v2 (which drops it)
            # runs in the same call: the host's users table is not indexed
            # only to be unindexed.
            if v == 1,
              do: Workshop.Migrations.V1.up(one_owner_index: to < 2),
              else: module(v).up()
          end

          record(to)
        end

        :ok
    end
  end

  @doc """
  Take a host's own Workshop tables, made before this library, as version
  1: verify that they are exactly v1's shape, then record the version,
  touching nothing else. Run `up/1` after it for the later versions.

  What is verified (docs/host.md, "Adopting tables you already have"):
  v1's five tables are there with exactly v1's columns (type, nullability,
  default), constraints (primary keys, foreign keys, checks: names and
  definitions) and indexes; an extra index of the host's on them is
  allowed unless it is unique. `users.workshop_role` is `text`, nullable,
  with no default, with v1's check `users_workshop_role_known`; v1's
  one-owner index, where it is there, is v1's. No table a later version
  makes exists yet. Anything else on `users` is the host's and not looked
  at.

  When they match, the only statement is the version stamp (the comment on
  `workshop_threads`). When they do not, raises
  `Workshop.Migration.ShapeError` with what differs, table by table, and
  changes nothing. A database already at a version is left alone.

  Options: `lock_timeout:` as in `up/1`.
  """
  def adopt(opts \\ []) do
    timeout = lock_timeout!(opts)
    settle()

    case state() do
      :empty ->
        raise ShapeError,
              "Workshop.Migration.adopt/1 refused: there is no workshop_threads table to adopt, " <>
                "so nothing was changed. A host without the Workshop's tables runs " <>
                "Workshop.Migration.up/1, which makes them."

      {:at, _} ->
        :ok

      :unversioned ->
        case Shape.diff(repo()) do
          [] ->
            transactional!("adopt/1")
            set_lock_timeout(timeout)
            # At once, not queued: an up/1 in the same host migration then
            # reads version 1.
            repo().query!(stamp_sql(1), [])
            :ok

          diff ->
            raise ShapeError,
                  "Workshop.Migration.adopt/1 refused: the tables here are not the Workshop's " <>
                    "version 1, so nothing was changed.\n" <>
                    Shape.format(diff) <>
                    "\nBring them to v1's shape with a migration of the host's own, then adopt " <>
                    "again (docs/host.md, \"Adopting tables you already have\")."
        end
    end
  end

  @doc """
  Take the tables down to before `version` (default 1: everything), newest
  first.

  Refuses, raising `Workshop.Migration.DataError` and changing nothing,
  when that would drop a table holding rows, a column holding values (any
  account's `users.workshop_role` among them) or delete messages, unless
  the caller passes `drop_data: true` (exactly `true`). A version whose
  tables and columns are still empty goes down as before. A host whose
  Workshop holds what people wrote should not reverse it at all: its
  migration's `down` is `def down, do: :ok`.

  Options: `version:`, `drop_data:`, `lock_timeout:` as in `up/1`.
  """
  def down(opts \\ []) do
    to = Keyword.get(opts, :version, 1)
    timeout = lock_timeout!(opts)
    settle()
    from = migrated_version()

    if from >= to do
      if Keyword.get(opts, :drop_data) != true, do: refuse_if_data!(from, to)
      transactional!("down/1")
      set_lock_timeout(timeout)

      for v <- from..to//-1 do
        # v2's down only restores v1's one-owner index (and refuses while
        # there are several owners); when v1 goes too, the column goes
        # with it, so there is nothing to restore.
        if not (v == 2 and to == 1), do: module(v).down()
      end

      if to > 1, do: record(to - 1)
    end

    :ok
  end

  @doc """
  Record that the database already holds `version`, touching nothing else
  and checking nothing. For experts: a host adopting tables it made itself
  wants `adopt/1`, which checks them first.
  """
  def stamp(opts) do
    record(Keyword.fetch!(opts, :version))
    :ok
  end

  @doc """
  The version the database holds: 0 when the tables are not there, or are
  there with no version recorded (made before the library: `adopt/1`).
  """
  def migrated_version do
    case state() do
      {:at, n} -> n
      _ -> 0
    end
  end

  # The host's own statements queued before this call in the same
  # migration (its users table, say) run first, so the catalog reads next
  # see them.
  defp settle, do: flush()

  defp state do
    case repo().query!("SELECT to_regclass('public.workshop_threads') IS NOT NULL", []).rows do
      [[false]] ->
        :empty

      [[true]] ->
        case repo().query!(
               "SELECT obj_description('public.workshop_threads'::regclass, 'pg_class')",
               []
             ).rows do
          [[comment]] when is_binary(comment) ->
            case Integer.parse(comment) do
              {n, ""} -> {:at, n}
              _ -> raise "workshop_threads carries the comment #{inspect(comment)}, not a version"
            end

          _ ->
            :unversioned
        end
    end
  end

  # ---- down's guard ----

  # What each version's down takes away that can hold data: a table (any
  # row), or rows of a table that would lose a value or be deleted.
  defp losses(1) do
    [
      {:table, "workshop_releases"},
      {:table, "workshop_reads"},
      {:table, "workshop_files"},
      {:table, "workshop_messages"},
      {:table, "workshop_threads"},
      {:rows, "users", "workshop_role", "workshop_role IS NOT NULL"}
    ]
  end

  defp losses(2), do: []

  defp losses(3) do
    [
      {:table, "workshop_reactions"},
      {:table, "workshop_tags"},
      {:rows, "workshop_messages", "aside", "aside"}
    ]
  end

  defp losses(4), do: [{:rows, "workshop_threads", "named", "named"}]

  defp losses(5) do
    [
      {:table, "workshop_agents"},
      {:rows, "workshop_threads", "agent_id",
       "agent_id IS NOT NULL OR status_agent_id IS NOT NULL"},
      {:rows, "workshop_messages", "agent_id",
       "agent_id IS NOT NULL OR handover_ref IS NOT NULL OR kind = 'handover'"}
    ]
  end

  defp losses(6), do: [{:rows, "workshop_reads", "reactions_seen_at", "TRUE"}]

  defp losses(7) do
    [
      {:table, "workshop_agent_event_reads"},
      {:table, "workshop_agent_events"},
      {:table, "workshop_agent_requests"},
      {:table, "workshop_agent_prefs"},
      {:table, "workshop_presence"},
      {:rows, "workshop_messages", "routed",
       "routed OR routed_agent_id IS NOT NULL OR move_agent_id IS NOT NULL OR kind = 'move'"}
    ]
  end

  defp losses(8), do: [{:table, "workshop_pins"}]

  defp refuse_if_data!(from, to) do
    found =
      from..to//-1
      |> Enum.flat_map(&losses/1)
      |> Enum.uniq()
      |> Enum.map(&{&1, held(&1)})
      |> Enum.filter(fn {_, n} -> n > 0 end)

    if found != [] do
      lines =
        Enum.map_join(found, "\n", fn
          {{:table, t}, n} -> "  #{t}: #{n} #{rows(n)}"
          {{:rows, t, c, _}, n} -> "  #{t}.#{c}: #{n} #{rows(n)} would lose a value"
        end)

      raise DataError,
            "Workshop.Migration.down(version: #{to}) refused: it would delete data, so nothing " <>
              "was changed.\n" <>
              lines <>
              "\nA host whose Workshop holds data it keeps should not reverse it: write " <>
              "`def down, do: :ok` in its migration. To delete this data anyway, pass " <>
              "drop_data: true."
    end
  end

  defp rows(1), do: "row"
  defp rows(_), do: "rows"

  defp held({:table, table}) do
    if relation?(table), do: count("SELECT count(*) FROM #{table}"), else: 0
  end

  defp held({:rows, table, column, where}) do
    if column?(table, column),
      do: count("SELECT count(*) FROM #{table} WHERE #{where}"),
      else: 0
  end

  defp relation?(table) do
    [[found]] = repo().query!("SELECT to_regclass($1) IS NOT NULL", ["public." <> table]).rows
    found
  end

  defp column?(table, column) do
    repo().query!(
      "SELECT 1 FROM information_schema.columns " <>
        "WHERE table_schema = 'public' AND table_name = $1 AND column_name = $2",
      [table, column]
    ).rows != []
  end

  defp count(sql) do
    [[n]] = repo().query!(sql, []).rows
    n
  end

  # ---- locks and the transaction ----

  defp lock_timeout!(opts) do
    case Keyword.get(opts, :lock_timeout, "5s") do
      n when is_integer(n) and n >= 0 ->
        Integer.to_string(n)

      s when is_binary(s) ->
        if Regex.match?(~r/\A[0-9]+(us|ms|s|min|h|d)?\z/, s),
          do: s,
          else:
            raise(
              ArgumentError,
              "lock_timeout must be like \"5s\" or \"500ms\", not #{inspect(s)}"
            )

      other ->
        raise ArgumentError,
              "lock_timeout must be like \"5s\" or \"500ms\", not #{inspect(other)}"
    end
  end

  defp set_lock_timeout(value), do: repo().query!("SET LOCAL lock_timeout = '#{value}'", [])

  # Every statement here is transactional DDL: run outside the host
  # migration's transaction (@disable_ddl_transaction), a failure could
  # leave half a version behind, so it is refused before anything runs.
  defp transactional!(what) do
    if not repo().in_transaction?() do
      raise "Workshop.Migration.#{what} must run inside the host migration's transaction " <>
              "(do not set @disable_ddl_transaction in it); nothing was changed."
    end
  end

  defp record(version), do: execute(stamp_sql(version))

  defp stamp_sql(version),
    do: "COMMENT ON TABLE public.workshop_threads IS '#{Integer.to_string(version)}'"

  defp module(1), do: Workshop.Migrations.V1
  defp module(2), do: Workshop.Migrations.V2
  defp module(3), do: Workshop.Migrations.V3
  defp module(4), do: Workshop.Migrations.V4
  defp module(5), do: Workshop.Migrations.V5
  defp module(6), do: Workshop.Migrations.V6
  defp module(7), do: Workshop.Migrations.V7
  defp module(8), do: Workshop.Migrations.V8
end
