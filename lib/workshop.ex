defmodule Workshop do
  @moduledoc """
  A private chat inside a Phoenix app where role-holders (owners and
  members) talk with a development agent that reads and writes through a
  token API, posts ship cards only an owner can approve, and records
  releases (README.md, docs/workshop.md).

  What the host's own pages ask (docs/host.md):

    * `enter?/1`: may this reader see the Workshop? The host's page route
      (`/workshop`, `/workshop/t/:id`, `/workshop/releases`) serves its app
      shell when true and its unknown page otherwise.
    * `role/1`: the role the host's shell shows (`"owner"`, `"member"` or
      nil), so its first frame knows whether to draw the Workshop's row.
    * `me/1`: `%{role, unread}` for the host's `/me` answer, or nil.
    * `Workshop.Bell`: the entries for the host's notification bell.

  `reader` is always the account id the host names for the request
  (`c:Workshop.Host.reader/1`): nil for a guest and for any session that
  must not see the Workshop.
  """

  @version Mix.Project.config()[:version]

  @doc """
  This release of the library, as in its `mix.exs` (CHANGELOG.md). The
  newest migration version it knows is `Workshop.Migration.current_version/0`.
  """
  def version, do: @version

  @doc "Whether the reader holds a role (and so the Workshop exists for it)."
  def enter?(reader), do: match?({:ok, _}, Workshop.Rules.enter(reader))

  @doc "The reader's role, \"owner\" or \"member\", or nil."
  def role(reader), do: Workshop.Rules.shown_role(reader)

  @doc """
  `%{role: role, unread: n}` for a role-holder (`unread`: threads where the
  agent wrote since the reader read them), nil for everyone else, whose
  `/me` should carry no `workshop` key at all.
  """
  def me(reader) do
    case Workshop.Rules.enter(reader) do
      {:ok, {_, role}} -> %{role: role, unread: Workshop.Bell.unread(reader)}
      _ -> nil
    end
  end
end
