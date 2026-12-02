defmodule Workshop.Migrations.V6 do
  @moduledoc """
  Version 6: reaction notes (docs/workshop.md, "The bell"):

    * `workshop_reads.reactions_seen_at` (timestamp, not null, default
      the moment of the migration for the rows already there): until when
      the reader has seen the reactions on their messages in the thread.
      A read mark is a message id, and a reaction is no message, so the
      mark alone cannot say whether a reaction landed after it was read.

  Expand-only: a column whose default is fixed when it is added (no row
  is rewritten; every reaction before it counts as seen). Code running
  v5's library leaves it as it is.

  `down` drops the column.
  """

  use Ecto.Migration

  def up do
    alter table(:workshop_reads) do
      add_if_not_exists :reactions_seen_at, :naive_datetime_usec,
        null: false,
        default: fragment("(now() AT TIME ZONE 'UTC')")
    end
  end

  def down do
    alter table(:workshop_reads) do
      remove_if_exists :reactions_seen_at, :naive_datetime_usec
    end
  end
end
