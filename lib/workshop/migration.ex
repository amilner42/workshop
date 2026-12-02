defmodule Workshop.Migration do
  @moduledoc """
  The Workshop's tables, by version, run from a migration of the host's
  (docs/host.md, "The migration"):

      defmodule MyApp.Repo.Migrations.AddWorkshop do
        use Ecto.Migration

        def up, do: Workshop.Migration.up(version: 1)
        def down, do: Workshop.Migration.down(version: 1)
      end

  A later release of the library that adds a version is adopted with a new
  host migration: `up(version: N)` / `down(version: N)`.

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

  **Tables made before this library.** v1 makes each piece only where it
  is missing (`create_if_not_exists`, `add_if_not_exists`, constraints
  guarded by name), so an app whose database already holds the Workshop's
  tables in exactly v1's shape runs `up(version: 1)` as a no-op that only
  records the version. `stamp/1` records a version without touching
  anything else.

  The tables are in the `public` schema.
  """

  use Ecto.Migration

  @current 8

  @doc "The newest version this release of the library knows."
  def current_version, do: @current

  @doc "Bring the tables up to `version` (default: the newest)."
  def up(opts \\ []) do
    to = Keyword.get(opts, :version, @current)
    from = migrated_version()

    if from < to do
      for v <- (from + 1)..to//1, do: module(v).up()
      record(to)
    end

    :ok
  end

  @doc """
  Take the tables down to before `version` (default 1: everything), newest
  first.
  """
  def down(opts \\ []) do
    to = Keyword.get(opts, :version, 1)
    from = migrated_version()

    if from >= to do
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

  @doc "Record that the database already holds `version`, touching nothing else."
  def stamp(opts) do
    record(Keyword.fetch!(opts, :version))
    :ok
  end

  @doc """
  The version the database holds: 0 when the tables are not there, or are
  there with no version recorded (made before the library; v1 is
  idempotent over them).
  """
  def migrated_version do
    case repo().query!("SELECT to_regclass('public.workshop_threads') IS NOT NULL", []).rows do
      [[false]] ->
        0

      [[true]] ->
        case repo().query!(
               "SELECT obj_description('public.workshop_threads'::regclass, 'pg_class')",
               []
             ).rows do
          [[comment]] when is_binary(comment) ->
            case Integer.parse(comment) do
              {n, ""} -> n
              _ -> raise "workshop_threads carries the comment #{inspect(comment)}, not a version"
            end

          _ ->
            0
        end
    end
  end

  defp record(version) do
    execute("COMMENT ON TABLE public.workshop_threads IS '#{Integer.to_string(version)}'")
  end

  defp module(1), do: Workshop.Migrations.V1
  defp module(2), do: Workshop.Migrations.V2
  defp module(3), do: Workshop.Migrations.V3
  defp module(4), do: Workshop.Migrations.V4
  defp module(5), do: Workshop.Migrations.V5
  defp module(6), do: Workshop.Migrations.V6
  defp module(7), do: Workshop.Migrations.V7
  defp module(8), do: Workshop.Migrations.V8
end
