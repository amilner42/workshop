defmodule Workshop.Migrations.V8 do
  @moduledoc """
  Version 8: personal pins (docs/workshop.md, "Pins"):

    * `workshop_pins`: a thread a person pinned for themselves (`user_id`,
      `thread_id`, the key, and `pinned_at`). Nobody else's list changes
      and nobody else reads it; never the agent's. Goes with the account and
      with the thread.

  Expand-only: one new table. `down` drops it.
  """

  use Ecto.Migration

  def up do
    create_if_not_exists table(:workshop_pins, primary_key: false) do
      add :user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true

      add :thread_id, references(:workshop_threads, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :pinned_at, :utc_datetime_usec, null: false
    end
  end

  def down do
    drop_if_exists table(:workshop_pins)
  end
end
