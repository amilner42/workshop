defmodule Workshop.Queries.Guard do
  @moduledoc """
  Whether saved queries may run at all on this repo's database role (and
  every role its session can become: a member of, inheriting or not, or
  the session user after a host's `SET ROLE`)
  (docs/workshop.md, "Queries and charts"; docs/host.md, "Fencing
  queries"), asked once a node per repo with one catalog query and kept.
  Queries are **off**, with a plain sentence and no switch to override it,
  when the role can do more than read this app's data from a read-only
  transaction:

    * a **superuser**: server files, other roles' password hashes, ending
      any session, replication slots that outlive the rollback;
    * **REPLICATION**: replication slots and the WAL stream;
    * a member of **pg_read_server_files**, **pg_write_server_files** or
      **pg_execute_server_program** (the server's files and programs),
      **pg_signal_backend** (ending other roles' sessions),
      **pg_monitor** (every session's SQL and the server's settings),
      **pg_read_all_data** (every table of every database the role can
      reach, not only this app's) or **pg_checkpoint** (forcing
      checkpoints);
    * able to use **dblink** or **postgres_fdw** (EXECUTE on a dblink
      function, USAGE on a foreign server or data wrapper): a second
      connection that is not read-only, commits its own writes, can
      outlive the rollback and can reach the database host's network.

  A role that may EXECUTE `pg_logical_emit_message` (every role, unless
  revoked) can write WAL from a read-only transaction: a warning for the
  owners, not a refusal (docs/host.md has the REVOKE).
  """

  @refused_roles ~w(pg_read_server_files pg_write_server_files pg_execute_server_program
                    pg_signal_backend pg_monitor pg_read_all_data pg_checkpoint)

  @off_prefix "Queries are off: "

  @doc """
  `{:ok, warnings}` or `{:off, sentence}` for `repo`'s role, asked with
  `query` (a function of SQL and params answering `{:ok, result}`) the
  first time and kept for the node's life: a role made more powerful
  later is not noticed until the node restarts.
  """
  def check(repo, query) do
    key = {__MODULE__, repo}

    case :persistent_term.get(key, nil) do
      nil ->
        case ask(query) do
          # Not kept: the next run asks again.
          {:unknown, sentence} ->
            {:off, sentence}

          answer ->
            :persistent_term.put(key, answer)
            answer
        end

      answer ->
        answer
    end
  end

  @doc "Forget what was learned (the tests)."
  def forget(repo), do: :persistent_term.erase({__MODULE__, repo})

  defp ask(query) do
    # Every role this session can become, not only the one it is now: a
    # query can `set_config('role', ...)` to any role the session user is
    # a member of (inheriting or not, directly or not), or back to the
    # session user. Each is checked.
    sql = """
    WITH r AS (
      SELECT oid, rolname, rolsuper, rolreplication FROM pg_roles
      WHERE pg_has_role(session_user, oid, 'MEMBER') OR rolname IN (session_user, current_user))
    SELECT
      (SELECT bool_or(rolsuper) FROM r WHERE rolname IN (session_user, current_user)),
      (SELECT coalesce(string_agg(rolname, ', ' ORDER BY rolname), '') FROM r WHERE rolsuper),
      (SELECT bool_or(rolreplication) FROM r),
      (SELECT coalesce(string_agg(rolname, ', ' ORDER BY rolname), '') FROM r WHERE rolname = ANY($1)),
      EXISTS (SELECT 1 FROM r, pg_proc p WHERE p.proname LIKE 'dblink%' AND has_function_privilege(r.oid, p.oid, 'EXECUTE')),
      EXISTS (SELECT 1 FROM r, pg_foreign_server s WHERE has_server_privilege(r.oid, s.oid, 'USAGE'))
        OR EXISTS (SELECT 1 FROM r, pg_foreign_data_wrapper w WHERE w.fdwname <> 'dblink_fdw'
                     AND has_foreign_data_wrapper_privilege(r.oid, w.oid, 'USAGE')),
      EXISTS (SELECT 1 FROM r, pg_proc p WHERE p.proname = 'pg_logical_emit_message'
                AND has_function_privilege(r.oid, p.oid, 'EXECUTE'))
    """

    case query.(sql, [@refused_roles]) do
      {:ok, %{rows: [[super?, supers, replication?, roles, dblink?, fdw?, emit?]]}} ->
        cond do
          super? ->
            off("this app connects to its database as a superuser.")

          supers != "" ->
            off("this app's database role can become #{supers}, a superuser.")

          replication? ->
            off("this app's database role, or a role it can become, has REPLICATION.")

          roles != "" ->
            off("this app's database role is or can become #{roles}.")

          dblink? ->
            off(
              "this app's database role can use dblink, a second connection that is not read-only."
            )

          fdw? ->
            off(
              "this app's database role can use a foreign server (postgres_fdw), a second connection that is not read-only."
            )

          true ->
            {:ok,
             if(emit?,
               do: [
                 "This app's database role can call pg_logical_emit_message, which writes to the database's log even from a read-only query. See docs/host.md, Fencing queries."
               ],
               else: []
             )}
        end

      _ ->
        {:unknown,
         @off_prefix <> "the database would not say what this app's role may do. Try again."}
    end
  end

  defp off(why), do: {:off, @off_prefix <> why <> " See docs/host.md, Fencing queries."}
end
