defmodule Workshop.Migration.Shape do
  @moduledoc """
  Version 1's shape, as Postgres's catalog renders it, and the check
  `Workshop.Migration.adopt/1` makes against a database before it records
  that version (docs/host.md, "Adopting tables you already have").

  What must match:

    * v1's five tables: exactly v1's columns (type, nullability, default:
      none missing, none extra, none different) and exactly v1's
      constraints (primary keys, foreign keys, checks, by name and
      definition; Postgres 18's NOT NULL constraints are left to the
      columns' nullability). Every v1 index, by name and definition; an
      extra index of the host's is allowed unless it is unique (a unique
      index could refuse the library's writes).
    * `users.workshop_role`: `text`, nullable, no default, with v1's check
      `users_workshop_role_known`. v1's one-owner index may be there (then
      it must be v1's) or not (v2 drops it anyway). Nothing else on
      `users` is looked at: the rest of it is the host's.
    * No table that a later version makes exists yet (its
      `create_if_not_exists` would take it as made).
    * Nothing outside them is tied to them: no other table's foreign key
      into them, no trigger that is not Postgres's own, no rule, no row
      level security or policy. Views that read them are allowed
      (`views/1`).

  Column types are `format_type` (modifiers included); invalid indexes
  are refused. Collations are deliberately not compared. Only the catalog
  is read.
  """

  @tables ~w(workshop_threads workshop_messages workshop_files workshop_reads workshop_releases)

  @later_tables ~w(workshop_tags workshop_reactions workshop_agents workshop_presence
                   workshop_agent_prefs workshop_agent_requests workshop_agent_events
                   workshop_agent_event_reads workshop_pins workshop_telegram
                   workshop_truths workshop_truth_tags workshop_truth_links
                   workshop_truth_cites workshop_truth_disputes workshop_truth_events
                   workshop_truth_event_reads workshop_docs workshop_doc_tags
                   workshop_queries workshop_doc_views
                   workshop_doc_mentions workshop_doc_events workshop_forms workshop_grids)

  @role_column {"workshop_role", "text", "YES", nil}
  @role_check {"users_workshop_role_known",
               "CHECK (((workshop_role IS NULL) OR (workshop_role = ANY (ARRAY['owner'::text, 'member'::text]))))"}
  @owner_index {"users_one_workshop_owner",
                "CREATE UNIQUE INDEX users_one_workshop_owner ON public.users USING btree (workshop_role) WHERE (workshop_role = 'owner'::text)"}

  # {table, [{column, format_type (with modifiers), nullable, default}],
  #  [{constraint, definition}], [{index, definition}]}
  @expected %{
    "workshop_threads" => %{
      columns: [
        {"id", "bigint", "NO", "nextval('workshop_threads_id_seq'::regclass)"},
        {"title", "text", "NO", nil},
        {"created_by", "uuid", "YES", nil},
        {"archived_at", "timestamp without time zone", "YES", nil},
        {"last_message_at", "timestamp without time zone", "NO", nil},
        {"status_state", "text", "YES", nil},
        {"status_text", "text", "YES", nil},
        {"status_at", "timestamp without time zone", "YES", nil},
        {"inserted_at", "timestamp without time zone", "NO", nil}
      ],
      constraints: [
        {"workshop_threads_created_by_fkey",
         "FOREIGN KEY (created_by) REFERENCES users(id) ON DELETE SET NULL"},
        {"workshop_threads_pkey", "PRIMARY KEY (id)"}
      ],
      indexes: [
        {"workshop_threads_last_message_at_index",
         "CREATE INDEX workshop_threads_last_message_at_index ON public.workshop_threads USING btree (last_message_at)"},
        {"workshop_threads_pkey",
         "CREATE UNIQUE INDEX workshop_threads_pkey ON public.workshop_threads USING btree (id)"}
      ]
    },
    "workshop_messages" => %{
      columns: [
        {"id", "bigint", "NO", "nextval('workshop_messages_id_seq'::regclass)"},
        {"thread_id", "bigint", "NO", nil},
        {"author_kind", "text", "NO", nil},
        {"user_id", "uuid", "YES", nil},
        {"author_role", "text", "YES", nil},
        {"kind", "text", "NO", nil},
        {"body", "text", "NO", "''::text"},
        {"replies", "text[]", "NO", "ARRAY[]::text[]"},
        {"approval_title", "text", "YES", nil},
        {"approval_ref", "text", "YES", nil},
        {"approval_state", "text", "YES", nil},
        {"answered_by", "uuid", "YES", nil},
        {"answered_at", "timestamp without time zone", "YES", nil},
        {"answered_role", "text", "YES", nil},
        {"answer_of", "bigint", "YES", nil},
        {"inserted_at", "timestamp without time zone", "NO", nil},
        {"spent_at", "timestamp without time zone", "YES", nil},
        {"withdrawn_at", "timestamp without time zone", "YES", nil}
      ],
      constraints: [
        {"workshop_messages_answer_of_fkey",
         "FOREIGN KEY (answer_of) REFERENCES workshop_messages(id) ON DELETE SET NULL"},
        {"workshop_messages_answered_by_fkey",
         "FOREIGN KEY (answered_by) REFERENCES users(id) ON DELETE SET NULL"},
        {"workshop_messages_approval_state",
         "CHECK (((approval_state IS NULL) OR (approval_state = ANY (ARRAY['pending'::text, 'approved'::text, 'declined'::text, 'withdrawn'::text]))))"},
        {"workshop_messages_author",
         "CHECK ((((author_kind = 'user'::text) AND (kind = ANY (ARRAY['text'::text, 'answer'::text]))) OR ((author_kind = 'agent'::text) AND (user_id IS NULL) AND (kind = ANY (ARRAY['text'::text, 'status'::text, 'approval'::text])))))"},
        {"workshop_messages_pkey", "PRIMARY KEY (id)"},
        {"workshop_messages_thread_id_fkey",
         "FOREIGN KEY (thread_id) REFERENCES workshop_threads(id) ON DELETE CASCADE"},
        {"workshop_messages_user_id_fkey",
         "FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE SET NULL"}
      ],
      indexes: [
        {"workshop_messages_one_card_a_ref",
         "CREATE UNIQUE INDEX workshop_messages_one_card_a_ref ON public.workshop_messages USING btree (approval_ref) WHERE (kind = 'approval'::text)"},
        {"workshop_messages_pending_cards",
         "CREATE INDEX workshop_messages_pending_cards ON public.workshop_messages USING btree (thread_id) WHERE (approval_state = 'pending'::text)"},
        {"workshop_messages_pkey",
         "CREATE UNIQUE INDEX workshop_messages_pkey ON public.workshop_messages USING btree (id)"},
        {"workshop_messages_thread_id_id_index",
         "CREATE INDEX workshop_messages_thread_id_id_index ON public.workshop_messages USING btree (thread_id, id)"}
      ]
    },
    "workshop_files" => %{
      columns: [
        {"id", "bigint", "NO", "nextval('workshop_files_id_seq'::regclass)"},
        {"message_id", "bigint", "YES", nil},
        {"content_type", "text", "NO", nil},
        {"size", "integer", "NO", nil},
        {"width", "integer", "NO", nil},
        {"height", "integer", "NO", nil},
        {"bytes", "bytea", "NO", nil},
        {"inserted_at", "timestamp without time zone", "NO", nil}
      ],
      constraints: [
        {"workshop_files_message_id_fkey",
         "FOREIGN KEY (message_id) REFERENCES workshop_messages(id) ON DELETE CASCADE"},
        {"workshop_files_pkey", "PRIMARY KEY (id)"}
      ],
      indexes: [
        {"workshop_files_inserted_at_index",
         "CREATE INDEX workshop_files_inserted_at_index ON public.workshop_files USING btree (inserted_at)"},
        {"workshop_files_message_id_index",
         "CREATE INDEX workshop_files_message_id_index ON public.workshop_files USING btree (message_id)"},
        {"workshop_files_pkey",
         "CREATE UNIQUE INDEX workshop_files_pkey ON public.workshop_files USING btree (id)"}
      ]
    },
    "workshop_reads" => %{
      columns: [
        {"user_id", "uuid", "NO", nil},
        {"thread_id", "bigint", "NO", nil},
        {"last_read_message_id", "bigint", "NO", nil}
      ],
      constraints: [
        {"workshop_reads_pkey", "PRIMARY KEY (user_id, thread_id)"},
        {"workshop_reads_thread_id_fkey",
         "FOREIGN KEY (thread_id) REFERENCES workshop_threads(id) ON DELETE CASCADE"},
        {"workshop_reads_user_id_fkey",
         "FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE"}
      ],
      indexes: [
        {"workshop_reads_pkey",
         "CREATE UNIQUE INDEX workshop_reads_pkey ON public.workshop_reads USING btree (user_id, thread_id)"}
      ]
    },
    "workshop_releases" => %{
      columns: [
        {"id", "bigint", "NO", "nextval('workshop_releases_id_seq'::regclass)"},
        {"version", "text", "NO", nil},
        {"number", "bigint", "NO", nil},
        {"sha", "text", "NO", nil},
        {"body", "text", "NO", nil},
        {"thread_ids", "bigint[]", "NO", "ARRAY[]::bigint[]"},
        {"shipped_at", "timestamp without time zone", "NO", nil},
        {"inserted_at", "timestamp without time zone", "NO", nil},
        {"updated_at", "timestamp without time zone", "NO", nil}
      ],
      constraints: [
        {"workshop_releases_pkey", "PRIMARY KEY (id)"},
        {"workshop_releases_sha", "CHECK ((sha ~ '^[0-9a-f]{40}$'::text))"},
        {"workshop_releases_version", "CHECK ((version ~ '^v[0-9]+$'::text))"}
      ],
      indexes: [
        {"workshop_releases_number_index",
         "CREATE UNIQUE INDEX workshop_releases_number_index ON public.workshop_releases USING btree (number)"},
        {"workshop_releases_pkey",
         "CREATE UNIQUE INDEX workshop_releases_pkey ON public.workshop_releases USING btree (id)"},
        {"workshop_releases_version_index",
         "CREATE UNIQUE INDEX workshop_releases_version_index ON public.workshop_releases USING btree (version)"}
      ]
    }
  }

  @doc "The tables v1 makes."
  def tables, do: @tables

  @doc "What differs from v1's shape, as `[{table, [line]}]`; `[]` when it matches."
  def diff(repo) do
    found = read(repo, ["users" | @tables])

    later =
      for t <- @later_tables,
          Map.has_key?(found.tables, t),
          do: {t, ["exists already, and a later version of the library makes it"]}

    users = {"users", users_diff(found)}

    workshop =
      for t <- @tables do
        if Map.has_key?(found.tables, t),
          do: {t, table_diff(t, found)},
          else: {t, ["missing table"]}
      end

    Enum.reject([users | workshop] ++ later, fn {_, lines} -> lines == [] end)
  end

  @doc "A diff as indented lines, table by table."
  def format(diff) do
    Enum.map_join(diff, "\n", fn {table, lines} ->
      "  #{table}:\n" <> Enum.map_join(lines, "\n", &("    " <> &1))
    end)
  end

  @doc false
  # The shape as it is, for v1's tables (and, to write @expected, from a
  # database the library made).
  def actual(repo) do
    found = read(repo, @tables)

    for t <- @tables, into: %{} do
      {t,
       %{
         columns: Map.get(found.columns, t, []),
         constraints: for({n, d, _} <- Map.get(found.constraints, t, []), do: {n, d}),
         indexes: for({n, d, _, _} <- Map.get(found.indexes, t, []), do: {n, d})
       }}
    end
  end

  @doc false
  def expected, do: @expected

  defp users_diff(found) do
    if not Map.has_key?(found.tables, "users") do
      ["missing table: the Workshop needs the host's users table"]
    else
      {name, _, _, _} = @role_column
      columns = Map.get(found.columns, "users", [])

      column =
        case List.keyfind(columns, name, 0) do
          nil ->
            ["missing column #{column_text(@role_column)}"]

          @role_column ->
            []

          other ->
            ["column #{name}: expected #{column_text(@role_column)}, found #{column_text(other)}"]
        end

      {check_name, _} = @role_check
      constraints = Map.get(found.constraints, "users", [])

      check =
        case List.keyfind(constraints, check_name, 0) do
          nil ->
            ["missing constraint #{elem(@role_check, 0)} #{elem(@role_check, 1)}"]

          {_, def, _} when def == elem(@role_check, 1) ->
            []

          {_, def, _} ->
            ["constraint #{check_name}: expected #{elem(@role_check, 1)}, found #{def}"]
        end

      {index_name, index_def} = @owner_index

      index =
        case List.keyfind(Map.get(found.indexes, "users", []), index_name, 0) do
          nil -> []
          {_, _, _, false} -> ["index #{index_name} is invalid (an interrupted build): drop it"]
          {_, ^index_def, _, _} -> []
          {_, def, _, _} -> ["index #{index_name}: expected #{index_def}, found #{def}"]
        end

      column ++ check ++ index
    end
  end

  defp table_diff(t, found) do
    want = Map.fetch!(@expected, t)
    have_columns = Map.get(found.columns, t, [])
    have_constraints = Map.get(found.constraints, t, [])
    have_indexes = Map.get(found.indexes, t, [])

    columns =
      Enum.flat_map(want.columns, fn {name, _, _, _} = w ->
        case List.keyfind(have_columns, name, 0) do
          nil -> ["missing column #{column_text(w)}"]
          ^w -> []
          h -> ["column #{name}: expected #{column_text(w)}, found #{column_text(h)}"]
        end
      end) ++
        for {name, _, _, _} = h <- have_columns,
            not List.keymember?(want.columns, name, 0),
            do: "extra column #{column_text(h)}"

    constraints =
      Enum.flat_map(want.constraints, fn {name, def} ->
        case List.keyfind(have_constraints, name, 0) do
          nil -> ["missing constraint #{name} #{def}"]
          {_, ^def, _} -> []
          {_, other, _} -> ["constraint #{name}: expected #{def}, found #{other}"]
        end
      end) ++
        for {name, def, _} <- have_constraints,
            not List.keymember?(want.constraints, name, 0),
            do: "extra constraint #{name} #{def}"

    indexes =
      Enum.flat_map(want.indexes, fn {name, def} ->
        case List.keyfind(have_indexes, name, 0) do
          nil -> ["missing index #{name}: #{def}"]
          {_, ^def, _, _} -> []
          {_, other, _, _} -> ["index #{name}: expected #{def}, found #{other}"]
        end
      end)

    invalid =
      for {name, _, _, false} <- have_indexes,
          do: "index #{name} is invalid (an interrupted build): drop it or rebuild it"

    extra_unique =
      for {name, def, unique?, _} <- have_indexes,
          unique?,
          not List.keymember?(want.indexes, name, 0),
          # A constraint's own index (a primary key, a unique constraint)
          # is reported with the constraint.
          not List.keymember?(have_constraints, name, 0),
          do: "extra unique index #{name}: #{def}"

    columns ++ constraints ++ indexes ++ invalid ++ extra_unique ++ Map.get(found.foreign, t, [])
  end

  defp column_text({name, type, nullable, default}) do
    "#{name} #{type}" <>
      if(nullable == "NO", do: " not null", else: " null") <>
      if(default, do: " default #{default}", else: "")
  end

  # The catalog, for these tables in public: which exist, their columns,
  # their constraints (but NOT NULL ones) and their indexes.
  defp read(repo, tables) do
    q = fn sql -> repo.query!(sql, [tables]).rows end

    existing =
      q.("""
      SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND c.relname = ANY($1)
      """)
      |> Map.new(fn [t] -> {t, true} end)

    later =
      repo.query!(
        """
        SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public' AND c.relname = ANY($1)
        """,
        [@later_tables]
      ).rows
      |> Map.new(fn [t] -> {t, true} end)

    columns =
      q.("""
      SELECT c.relname, a.attname,
             format_type(a.atttypid, a.atttypmod)
               || CASE WHEN a.attidentity <> '' THEN ' (identity)' ELSE '' END
               || CASE WHEN a.attgenerated <> '' THEN ' (generated)' ELSE '' END,
             CASE WHEN a.attnotnull THEN 'NO' ELSE 'YES' END,
             pg_get_expr(d.adbin, d.adrelid)
        FROM pg_attribute a
        JOIN pg_class c ON c.oid = a.attrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
       WHERE n.nspname = 'public' AND c.relname = ANY($1) AND c.relkind IN ('r', 'p')
         AND a.attnum > 0 AND NOT a.attisdropped
       ORDER BY c.relname, a.attnum
      """)
      |> Enum.group_by(&hd/1, fn [_, c, u, n, d] -> {c, u, n, d} end)

    constraints =
      q.("""
      SELECT c.relname, k.conname, pg_get_constraintdef(k.oid), k.contype
        FROM pg_constraint k
        JOIN pg_class c ON c.oid = k.conrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE n.nspname = 'public' AND c.relname = ANY($1) AND k.contype <> 'n'
       ORDER BY c.relname, k.conname
      """)
      |> Enum.group_by(&hd/1, fn [_, name, def, type] -> {name, def, type} end)

    indexes =
      q.("""
      SELECT t.relname, i.relname, pg_get_indexdef(x.indexrelid), x.indisunique, x.indisvalid
        FROM pg_index x
        JOIN pg_class i ON i.oid = x.indexrelid
        JOIN pg_class t ON t.oid = x.indrelid
        JOIN pg_namespace n ON n.oid = t.relnamespace
       WHERE n.nspname = 'public' AND t.relname = ANY($1)
       ORDER BY t.relname, i.relname
      """)
      |> Enum.group_by(&hd/1, fn [_, name, def, unique, valid] -> {name, def, unique, valid} end)

    %{
      tables: Map.merge(existing, later),
      columns: columns,
      constraints: constraints,
      indexes: indexes,
      foreign: foreign(repo)
    }
  end

  # What outside the Workshop's v1 tables is tied to them in a way that
  # could carry a delete or a write of the library's into the host's own
  # rows (a foreign key into them, ON DELETE CASCADE say), or run the
  # host's code on the library's writes (a trigger, a rule), or hide rows
  # from it (row level security). Each is refused, by table.
  defp foreign(repo) do
    q = fn sql -> repo.query!(sql, [@tables]).rows end

    keys =
      q.("""
      SELECT t.relname,
             'foreign key ' || k.conname || ' on ' || sn.nspname || '.' || s.relname ||
             ' references it (' || pg_get_constraintdef(k.oid) || '): a delete here could reach ' ||
             'that table''s rows'
        FROM pg_constraint k
        JOIN pg_class t ON t.oid = k.confrelid
        JOIN pg_namespace n ON n.oid = t.relnamespace
        JOIN pg_class s ON s.oid = k.conrelid
        JOIN pg_namespace sn ON sn.oid = s.relnamespace
       WHERE k.contype = 'f' AND n.nspname = 'public' AND t.relname = ANY($1)
         AND NOT (sn.nspname = 'public' AND s.relname = ANY($1))
       ORDER BY 1, 2
      """)

    triggers =
      q.("""
      SELECT c.relname, 'trigger ' || g.tgname || ': not the library''s; its writes would run it'
        FROM pg_trigger g
        JOIN pg_class c ON c.oid = g.tgrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE NOT g.tgisinternal AND n.nspname = 'public' AND c.relname = ANY($1)
       ORDER BY 1, 2
      """)

    policies =
      q.("""
      SELECT c.relname, 'row level security policy ' || p.polname
        FROM pg_policy p
        JOIN pg_class c ON c.oid = p.polrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE n.nspname = 'public' AND c.relname = ANY($1)
      UNION ALL
      SELECT c.relname, 'row level security is enabled'
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE n.nspname = 'public' AND c.relname = ANY($1) AND c.relrowsecurity
       ORDER BY 1, 2
      """)

    rules =
      q.("""
      SELECT c.relname, 'rule ' || r.rulename || ': not the library''s; its writes would run it'
        FROM pg_rewrite r
        JOIN pg_class c ON c.oid = r.ev_class
        JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE r.rulename <> '_RETURN' AND n.nspname = 'public' AND c.relname = ANY($1)
       ORDER BY 1, 2
      """)

    Enum.group_by(keys ++ triggers ++ policies ++ rules, &hd/1, fn [_, line] -> line end)
  end

  @doc """
  The views (and materialized views) that read the Workshop's v1 tables:
  allowed, since they only read and Postgres refuses to drop a table or
  column a view depends on (a later down fails instead of cascading), and
  named in adopt's warning and in its error.
  """
  def views(repo) do
    repo.query!(
      """
      SELECT DISTINCT vn.nspname || '.' || v.relname
        FROM pg_depend d
        JOIN pg_rewrite r ON r.oid = d.objid
        JOIN pg_class v ON v.oid = r.ev_class
        JOIN pg_namespace vn ON vn.oid = v.relnamespace
        JOIN pg_class t ON t.oid = d.refobjid
        JOIN pg_namespace n ON n.oid = t.relnamespace
       WHERE d.classid = 'pg_rewrite'::regclass AND d.refclassid = 'pg_class'::regclass
         AND v.relkind IN ('v', 'm') AND v.oid <> t.oid
         AND n.nspname = 'public' AND t.relname = ANY($1)
       ORDER BY 1
      """,
      [@tables]
    ).rows
    |> Enum.map(&hd/1)
  end
end
