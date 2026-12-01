defmodule Workshop.Migrations.V2 do
  @moduledoc """
  Version 2: any number of owners (docs/workshop.md, "Who can see it").

    * `up` drops v1's one-owner index (`users_one_workshop_owner`), where
      it exists. Nothing else changes: the role is still `owner`, `member`
      or null (v1's check stays). Dropping a uniqueness rule is a
      relaxation: code that expected one owner at most still runs on the
      new schema (it never relied on the index to read, only to refuse a
      second grant).
    * `down` makes the index again, only while at most one account holds
      `owner`; with two or more it raises, saying so, and changes nothing
      (revoke the extra owners first).

  v1 is left exactly as it was, so an app that already ran it never sees
  it change.
  """

  use Ecto.Migration

  def up do
    drop_if_exists index(:users, [:workshop_role], name: :users_one_workshop_owner)
  end

  def down do
    owners =
      case repo().query!("SELECT count(*) FROM users WHERE workshop_role = 'owner'", []).rows do
        [[n]] -> n
      end

    if owners > 1 do
      raise "The Workshop has #{owners} owners, and before version 2 it allows one at most: " <>
              "revoke all but one owner (mix workshop.revoke), then migrate down again"
    end

    create_if_not_exists unique_index(:users, [:workshop_role],
                           where: "workshop_role = 'owner'",
                           name: :users_one_workshop_owner
                         )
  end
end
