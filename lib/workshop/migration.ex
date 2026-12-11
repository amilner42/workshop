defmodule Workshop.Migration do
  @moduledoc """
  The Workshop's tables, by version, run from a migration of the host's
  (docs/host.md, "The migration"):

      defmodule MyApp.Repo.Migrations.AddWorkshop do
        use Ecto.Migration

        def up, do: Workshop.Migration.up(version: 17)

        # Never reverse the Workshop over data people wrote.
        def down, do: :ok
      end

  A host whose database already holds the Workshop's tables, made by its
  own migrations before this library, adopts them first (docs/host.md,
  "Adopting tables you already have"):

      def up do
        Workshop.Migration.adopt()
        Workshop.Migration.up(version: 17)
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
    * **v9**: an owner's Telegram (`Workshop.Migrations.V9`):
      `workshop_telegram`.
    * **v10**: the knowledge base (`Workshop.Migrations.V10`): truths, their
      tags, pointers, citations, disputes and bell events, and the
      `truth` and `dispute` lines.
    * **v11**: SHA-256 commits (`Workshop.Migrations.V11`): a release's
      `sha` may be 64 lowercase hex as well as 40 (`workshop_releases_sha`
      relaxed).
    * **v12**: docs (`Workshop.Migrations.V12`): `workshop_docs` (every
      version of every doc, each with who made it and why; the
      orientation) and `workshop_doc_tags`. From v12 nothing reads or
      writes v10's tables; a later version may drop them.
    * **v13**: saved queries (`Workshop.Migrations.V13`):
      `workshop_queries` (every version of every query, who and why).
    * **v14**: saved views of the docs (`Workshop.Migrations.V14`):
      `workshop_doc_views`.
    * **v15**: docs in the chat (`Workshop.Migrations.V15`): a doc's
      questions (`workshop_docs.questions`), `workshop_doc_mentions` and
      `workshop_doc_events`.
    * **v16**: questions in the chat (`Workshop.Migrations.V16`):
      `workshop_forms`.
    * **v17**: mock grids (`Workshop.Migrations.V17`): `workshop_grids`.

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

  require Logger

  alias Workshop.Migration.Shape

  # The newest version: the one place this release names it (the
  # registry `module/1` below lists every version's module).
  @current 17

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

  `keep_one_owner_index: true` (default false): passing over v2 without
  dropping v1's one-owner index. When adopting tables that already have
  the role column and its check, the call then takes no ACCESS EXCLUSIVE
  lock on `users`. From an empty database (a `users` table without the
  role column) v1's `ALTER TABLE users ADD COLUMN ...` still runs, under
  ACCESS EXCLUSIVE, and the index is made. The
  database is then at the version asked, with the index still there; no
  later `up/1` drops it (v2 is behind it), and a second owner's grant is
  refused with a sentence until `allow_several_owners/1` drops it.

  Within one call, every statement that takes ACCESS EXCLUSIVE on `users`
  runs before any that takes a weaker lock on it: never an upgrade, so
  never a lock-order deadlock with an app transaction.

  Raises `Workshop.Migration.ShapeError`, changing nothing, when the
  Workshop's tables are already there with no version recorded: they were
  made before the library, and `adopt/1` checks them first.
  """
  def up(opts \\ []) do
    to = version!(opts, @current)
    timeout = lock_timeout!(opts)
    keep = keep_one_owner_index!(opts)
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

          versions = (from + 1)..to//1
          keep_index? = keep or to < 2

          # First, the statements that take ACCESS EXCLUSIVE on the host's
          # users table (v1's role column and check, when missing; v2's
          # index drop), before anything takes a weaker lock on users (the
          # foreign keys' SHARE ROW EXCLUSIVE, the index's SHARE): a
          # transaction that asked for a weaker lock and then a stronger one
          # could deadlock with an app transaction that read users and then
          # writes it. Postgres would abort one of the two.
          if 1 in versions, do: Workshop.Migrations.V1.role_column()
          if 2 in versions and not keep_index?, do: Workshop.Migrations.V2.up()

          # Then the Workshop's own tables, version by version.
          for v <- versions, v != 2 do
            if v == 1, do: Workshop.Migrations.V1.tables(), else: module(v).up()
          end

          # v1's one-owner index (SHARE: weaker than the foreign keys' lock
          # already held, so never a wait) only when it is to stay: a call
          # that goes on to v2 drops it, so users is not indexed only to be
          # unindexed.
          if 1 in versions and keep_index?, do: Workshop.Migrations.V1.owner_index()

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
  makes exists yet. Types are compared with their modifiers and invalid
  indexes are refused. Nothing outside the v1 tables is tied to them: no
  other table's foreign key into them, no trigger of the host's, no rule,
  no row level security (views that read them are allowed and named in a
  warning). Anything else on `users` is the host's and not looked at.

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
        views = Shape.views(repo())

        view_note =
          if views == [],
            do: "",
            else:
              "\nViews that read these tables (allowed; they only read): " <>
                Enum.join(views, ", ")

        case Shape.diff(repo()) do
          [] ->
            transactional!("adopt/1")
            set_lock_timeout(timeout)
            # At once, not queued: an up/1 in the same host migration then
            # reads version 1.
            repo().query!(stamp_sql(1), [])

            if views != [],
              do: Logger.warning("Workshop.Migration.adopt/1: adopted." <> view_note)

            :ok

          diff ->
            raise ShapeError,
                  "Workshop.Migration.adopt/1 refused: the tables here are not the Workshop's " <>
                    "version 1, or something outside them is tied to them, so nothing was " <>
                    "changed.\n" <>
                    Shape.format(diff) <>
                    view_note <>
                    "\nBring them to v1's shape, and remove what ties other tables to them, " <>
                    "with a migration of the host's own, then adopt again (docs/host.md, " <>
                    "\"Adopting tables you already have\")."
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
    to = version!(opts, 1)
    timeout = lock_timeout!(opts)
    settle()
    from = migrated_version()

    if from >= to do
      transactional!("down/1")
      set_lock_timeout(timeout)
      # Locked before counting, inside the transaction: nobody writes what
      # is counted between the count and the drop.
      if Keyword.get(opts, :drop_data) != true, do: refuse_if_data!(from, to)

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
  Allow any number of owners on a database whose `up/1` kept v1's
  one-owner index (`keep_one_owner_index: true`): drop
  `users_one_workshop_owner`, alone, in its own host migration (ACCESS
  EXCLUSIVE on `users` for the drop, no scan). At version 1 it is v2 (the
  drop and the stamp). Idempotent: with the index already gone it issues
  nothing. Options: `lock_timeout:` as in `up/1`.
  """
  def allow_several_owners(opts \\ []) do
    timeout = lock_timeout!(opts)
    settle()

    case state() do
      :empty ->
        raise ShapeError,
              "Workshop.Migration.allow_several_owners/1 refused: there are no Workshop tables " <>
                "here; nothing was changed. Run Workshop.Migration.up/1."

      :unversioned ->
        raise ShapeError,
              "Workshop.Migration.allow_several_owners/1 refused: the Workshop's tables are here " <>
                "with no version recorded; nothing was changed. Call Workshop.Migration.adopt() first."

      {:at, 1} ->
        up(version: 2, lock_timeout: timeout)

      {:at, _} ->
        if owner_index?() do
          transactional!("allow_several_owners/1")
          set_lock_timeout(timeout)
          Workshop.Migrations.V2.up()
        end

        :ok
    end
  end

  @doc "Whether v1's one-owner index is on the host's users table."
  def owner_index? do
    repo().query!(
      "SELECT 1 FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid " <>
        "WHERE x.indrelid = to_regclass('users') AND i.relname = 'users_one_workshop_owner'",
      []
    ).rows != []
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
  defp losses(9), do: [{:table, "workshop_telegram"}]

  defp losses(10) do
    [
      {:table, "workshop_truth_cites"},
      {:table, "workshop_truth_event_reads"},
      {:table, "workshop_truth_events"},
      {:table, "workshop_truth_disputes"},
      {:table, "workshop_truth_links"},
      {:table, "workshop_truth_tags"},
      {:table, "workshop_truths"},
      {:rows, "workshop_threads", "truth_id", "truth_id IS NOT NULL"},
      {:rows, "workshop_messages", "truth_id",
       "truth_id IS NOT NULL OR kind IN ('truth', 'dispute')"}
    ]
  end

  # v11's down deletes the releases recorded with a 64-hex commit.
  defp losses(11), do: [{:rows, "workshop_releases", "sha", "sha !~ '^[0-9a-f]{40}$'"}]

  # v12's down drops the docs: anything but the library's own seed is data.
  defp losses(12) do
    [
      {:table, "workshop_doc_tags"},
      {:rows, "workshop_docs", "id", "actor_kind <> 'library'"}
    ]
  end

  # v13's down drops the saved queries.
  defp losses(13), do: [{:table, "workshop_queries"}]

  # v14's down drops the saved views.
  defp losses(14),
    do: [
      {:table, "workshop_doc_views"},
      {:rows, "workshop_doc_tags", "position", "position IS NOT NULL"}
    ]

  # v15's down drops the mentions, the doc events and the questions.
  defp losses(15),
    do: [
      {:table, "workshop_doc_mentions"},
      {:table, "workshop_doc_events"},
      {:rows, "workshop_docs", "questions", "cardinality(questions) > 0"}
    ]

  # v16's down drops the forms.
  defp losses(16), do: [{:table, "workshop_forms"}]

  # v17's down drops the grids' layouts (their images stay).
  defp losses(17), do: [{:table, "workshop_grids"}]

  defp refuse_if_data!(from, to) do
    losses = from..to//-1 |> Enum.flat_map(&losses/1) |> Enum.uniq()
    lock_for_count(losses)

    found =
      losses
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

  # The Workshop's tables the down will drop or alter are locked ACCESS
  # EXCLUSIVE (it would take that lock anyway). The host's users table is
  # locked SHARE: the lightest lock that stops every write (so no role is
  # granted between the count and the drop) while its reads go on. Held to
  # the end of the transaction, like every lock.
  defp lock_for_count(losses) do
    tables =
      losses
      |> Enum.map(fn
        {:table, t} -> t
        {:rows, t, _, _} -> t
      end)
      |> Enum.uniq()
      |> Enum.filter(&relation?/1)

    {users, workshop} = Enum.split_with(tables, &(&1 == "users"))

    for t <- Enum.sort(workshop),
        do: repo().query!("LOCK TABLE #{t} IN ACCESS EXCLUSIVE MODE", [])

    for t <- users, do: repo().query!("LOCK TABLE #{t} IN SHARE MODE", [])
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
    [[found]] = repo().query!("SELECT to_regclass($1) IS NOT NULL", [table]).rows
    found
  end

  defp column?(table, column) do
    repo().query!(
      "SELECT 1 FROM pg_attribute " <>
        "WHERE attrelid = to_regclass($1) AND attname = $2 AND NOT attisdropped",
      [table, column]
    ).rows != []
  end

  defp count(sql) do
    [[n]] = repo().query!(sql, []).rows
    n
  end

  # ---- options, locks and the transaction ----

  defp keep_one_owner_index!(opts) do
    case Keyword.get(opts, :keep_one_owner_index, false) do
      b when is_boolean(b) ->
        b

      other ->
        raise ArgumentError,
              "keep_one_owner_index must be true or false, not #{inspect(other)}"
    end
  end

  defp version!(opts, default) do
    case Keyword.get(opts, :version, default) do
      v when is_integer(v) and v >= 1 and v <= @current ->
        v

      other ->
        raise ArgumentError,
              "version must be an integer from 1 to #{@current} (this release's newest), " <>
                "not #{inspect(other)}; nothing was changed"
    end
  end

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
  defp module(9), do: Workshop.Migrations.V9
  defp module(10), do: Workshop.Migrations.V10
  defp module(11), do: Workshop.Migrations.V11
  defp module(12), do: Workshop.Migrations.V12
  defp module(13), do: Workshop.Migrations.V13
  defp module(14), do: Workshop.Migrations.V14
  defp module(15), do: Workshop.Migrations.V15
  defp module(16), do: Workshop.Migrations.V16
  defp module(17), do: Workshop.Migrations.V17
end
