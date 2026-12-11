defmodule Workshop.QueryTestRepo do
  @moduledoc false
  # Saved queries' runs in the tests: the same database, a real pool.
  use Ecto.Repo, otp_app: :workshop, adapter: Ecto.Adapters.Postgres
end
