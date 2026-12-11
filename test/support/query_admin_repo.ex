defmodule Workshop.QueryAdminRepo do
  @moduledoc false
  # The query tests' administrator: tables, grants, a superuser's refusal.
  use Ecto.Repo, otp_app: :workshop, adapter: Ecto.Adapters.Postgres
end
