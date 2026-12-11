defmodule Workshop.Docs.Views do
  @moduledoc """
  Saved views of the docs (docs/workshop.md, "Views"): the rules and the
  rows of `workshop_doc_views`. A view is a name, the tags a doc must
  carry, an optional "edited within" window in days, a tag scope to group
  by, an order and a layout. Not versioned: a view keeps who last changed
  it and when. At most 50 views.
  """

  alias Workshop.{Config, Docs}

  @max 50
  @slug ~r/^[a-z0-9][a-z0-9-]{0,39}$/
  @scope ~r/^[a-z0-9][a-z0-9-]{0,31}$/

  def max_views, do: @max
  def slug?(slug), do: is_binary(slug) and Regex.match?(@slug, slug)

  defp repo, do: Config.repo()
  defp query!(sql, params), do: repo().query!(sql, params)

  @now "(now() AT TIME ZONE 'UTC')"

  # ---------- Rules ----------

  @doc "The fields a create or an edit gives, checked: `{:ok, map}` or `{:error, sentence}`."
  def check(body, known_tags, base \\ %{}) do
    with {:ok, name} <- field(body, base, "name", :name, &check_name/1),
         {:ok, tags} <- field(body, base, "tags", :tags, &Docs.check_tags(&1, known_tags)),
         {:ok, edited} <- field(body, base, "edited_days", :edited_days, &check_days/1),
         {:ok, group} <- field(body, base, "group_by", :group_by, &check_scope/1),
         {:ok, sort} <-
           field(
             body,
             base,
             "sort",
             :sort,
             &one_of(&1, ~w(recent title), "An order is recent or title.")
           ),
         {:ok, layout} <-
           field(
             body,
             base,
             "layout",
             :layout,
             &one_of(&1, ~w(list board), "A layout is list or board.")
           ) do
      if layout == "board" and group == nil,
        do: {:error, "A board groups by a scope: choose one to group by."},
        else:
          {:ok,
           %{
             name: name,
             tags: tags,
             edited_days: edited,
             group_by: group,
             sort: sort,
             layout: layout
           }}
    end
  end

  defp field(body, base, key, atom, check) do
    cond do
      Map.has_key?(body, key) -> check.(body[key])
      Map.has_key?(base, atom) -> {:ok, Map.fetch!(base, atom)}
      true -> check.(nil)
    end
  end

  defp check_name(raw) when is_binary(raw) do
    case Docs.check_title(raw) do
      {:ok, name} ->
        if String.length(name) <= 60,
          do: {:ok, name},
          else: {:error, "A view's name is 60 characters at most."}

      {:error, s} ->
        {:error, String.replace(s, "A title", "A view's name")}
    end
  end

  defp check_name(_), do: {:error, "A view needs a name."}

  defp check_days(nil), do: {:ok, nil}
  defp check_days(n) when is_integer(n) and n >= 1 and n <= 365, do: {:ok, n}
  defp check_days(_), do: {:error, "Edited within is 1 to 365 days, or none."}

  defp check_scope(nil), do: {:ok, nil}
  defp check_scope(""), do: {:ok, nil}

  defp check_scope(s) when is_binary(s) do
    if Regex.match?(@scope, s),
      do: {:ok, s},
      else: {:error, "Group by a tag scope, such as status."}
  end

  defp check_scope(_), do: {:error, "Group by a tag scope, such as status."}

  defp one_of(nil, [first | _], _), do: {:ok, first}
  defp one_of(v, allowed, sentence), do: if(v in allowed, do: {:ok, v}, else: {:error, sentence})

  @doc "A view's slug from its name: lowercase words joined by hyphens, 40 at most."
  def slug_of(name) do
    slug =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 40)
      |> String.trim("-")

    if slug == "", do: "view", else: slug
  end

  # ---------- Rows ----------

  @cols "v.slug, v.name, v.tags, v.edited_days, v.group_by, v.sort, v.layout, v.updated_kind, " <>
          "(SELECT u.name FROM users u WHERE u.id = v.updated_by), " <>
          "(SELECT u.name FROM workshop_agents a JOIN users u ON u.id = a.user_id WHERE a.id = v.updated_agent), " <>
          "(extract(epoch from v.updated_at) * 1000)::bigint"

  defp row([slug, name, tags, days, group, sort, layout, kind, person, agent_person, at]) do
    by =
      case kind do
        "user" -> person || "Someone"
        "deployer" -> "The agent"
        _ -> (agent_person || "Someone") <> "'s agent"
      end

    %{
      slug: slug,
      name: name,
      tags: tags || [],
      edited_days: days,
      group_by: group,
      sort: sort,
      layout: layout,
      by: by,
      at_ms: at
    }
  end

  def all do
    query!("SELECT #{@cols} FROM workshop_doc_views v ORDER BY v.id", []).rows |> Enum.map(&row/1)
  end

  def get(slug) do
    query!("SELECT #{@cols} FROM workshop_doc_views v WHERE v.slug = $1", [slug]).rows
    |> Enum.map(&row/1)
    |> List.first()
  end

  defp actor_params({:user, id, _}), do: ["user", id, nil]
  defp actor_params(:deployer), do: ["deployer", nil, nil]
  defp actor_params({:builder, agent, _}), do: ["builder", nil, agent]

  @doc "A new view: `{:ok, view}` or `{:error, :full}`."
  def create(f, actor) do
    [kind, user, agent] = actor_params(actor)

    repo().transaction(fn ->
      query!("SELECT pg_advisory_xact_lock(hashtext('workshop_doc_views'))", [])
      [[n]] = query!("SELECT count(*) FROM workshop_doc_views", []).rows
      if n >= @max, do: repo().rollback(:full)

      taken =
        query!("SELECT slug FROM workshop_doc_views", []).rows |> List.flatten() |> MapSet.new()

      base = slug_of(f.name)

      slug =
        if MapSet.member?(taken, base),
          do:
            Enum.find_value(2..100, fn i ->
              s = String.slice(base, 0, 36) <> "-#{i}"
              if !MapSet.member?(taken, s), do: s
            end),
          else: base

      slug || repo().rollback(:full)

      query!(
        "INSERT INTO workshop_doc_views (slug, name, tags, edited_days, group_by, sort, layout, updated_kind, " <>
          "updated_by, updated_agent, inserted_at, updated_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, " <>
          "$9::text::uuid, $10, #{@now}, #{@now})",
        [slug, f.name, f.tags, f.edited_days, f.group_by, f.sort, f.layout, kind, user, agent]
      )

      get(slug)
    end)
  end

  @doc "A view changed in place (its slug stays): `{:ok, view}` or `{:error, :not_found}`."
  def update(slug, f, actor) do
    [kind, user, agent] = actor_params(actor)

    case query!(
           "UPDATE workshop_doc_views SET name = $2, tags = $3, edited_days = $4, group_by = $5, sort = $6, " <>
             "layout = $7, updated_kind = $8, updated_by = $9::text::uuid, updated_agent = $10, updated_at = #{@now} " <>
             "WHERE slug = $1",
           [slug, f.name, f.tags, f.edited_days, f.group_by, f.sort, f.layout, kind, user, agent]
         ) do
      %{num_rows: 1} -> {:ok, get(slug)}
      _ -> {:error, :not_found}
    end
  end

  def delete(slug) do
    case query!("DELETE FROM workshop_doc_views WHERE slug = $1", [slug]) do
      %{num_rows: 1} -> :ok
      _ -> {:error, :not_found}
    end
  end
end
