defmodule Workshop.Migrations.V4 do
  @moduledoc """
  Version 4: thread names (docs/workshop.md, "Thread names"):

    * `workshop_threads.named` (boolean, not null, default false): a person
      has named the thread (a title typed when making it, or a rename). The
      agent may rename a thread only while it is false: people's names win,
      the agent only supplies the default.

  Expand-only: a column with a constant default (no row is rewritten).
  Code running v3's library on this schema (during a rolling deploy)
  reads and writes as it did; a person's rename it makes leaves the flag
  false, so the agent could rename that thread once more.

  `down` drops the column.
  """

  use Ecto.Migration

  def up do
    alter table(:workshop_threads) do
      add_if_not_exists :named, :boolean, null: false, default: false
    end
  end

  def down do
    alter table(:workshop_threads) do
      remove_if_exists :named, :boolean
    end
  end
end
