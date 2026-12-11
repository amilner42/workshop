defmodule Workshop.ReferenceMigrations do
  @moduledoc false
  # The app this library came from made the Workshop's tables with these
  # five migrations, in this order (copied as they were, names made
  # neutral). The migration test builds a database with them and one with
  # `Workshop.Migration`, and compares the two shapes.

  defmodule AddUsersWorkshopRole do
    @moduledoc false
    use Ecto.Migration

    def change do
      alter table(:users) do
        add(:workshop_role, :text)
      end

      create(
        constraint(:users, :users_workshop_role_known,
          check: "workshop_role IS NULL OR workshop_role IN ('owner', 'member')"
        )
      )

      create(
        unique_index(:users, [:workshop_role],
          where: "workshop_role = 'owner'",
          name: :users_one_workshop_owner
        )
      )
    end
  end

  defmodule CreateWorkshop do
    @moduledoc false
    use Ecto.Migration

    def change do
      create table(:workshop_threads) do
        add(:title, :text, null: false)
        add(:created_by, references(:users, type: :uuid, on_delete: :nilify_all))
        add(:archived_at, :utc_datetime_usec)
        add(:last_message_at, :utc_datetime_usec, null: false)
        add(:status_state, :text)
        add(:status_text, :text)
        add(:status_at, :utc_datetime_usec)
        add(:inserted_at, :utc_datetime_usec, null: false)
      end

      create(index(:workshop_threads, [:last_message_at]))

      create table(:workshop_messages) do
        add(:thread_id, references(:workshop_threads, on_delete: :delete_all), null: false)
        add(:author_kind, :text, null: false)
        add(:user_id, references(:users, type: :uuid, on_delete: :nilify_all))
        add(:author_role, :text)
        add(:kind, :text, null: false)
        add(:body, :text, null: false, default: "")
        add(:replies, {:array, :text}, null: false, default: [])
        add(:approval_title, :text)
        add(:approval_ref, :text)
        add(:approval_state, :text)
        add(:answered_by, references(:users, type: :uuid, on_delete: :nilify_all))
        add(:answered_at, :utc_datetime_usec)
        add(:answered_role, :text)
        add(:answer_of, references(:workshop_messages, on_delete: :nilify_all))
        add(:inserted_at, :utc_datetime_usec, null: false)
      end

      create(index(:workshop_messages, [:thread_id, :id]))

      create(
        index(:workshop_messages, [:thread_id],
          where: "approval_state = 'pending'",
          name: :workshop_messages_pending_cards
        )
      )

      create(
        unique_index(:workshop_messages, [:approval_ref],
          where: "kind = 'approval'",
          name: :workshop_messages_one_card_a_ref
        )
      )

      create(
        constraint(:workshop_messages, :workshop_messages_author,
          check:
            "(author_kind = 'user' AND kind IN ('text', 'answer')) OR " <>
              "(author_kind = 'agent' AND user_id IS NULL AND kind IN ('text', 'status', 'approval'))"
        )
      )

      create(
        constraint(:workshop_messages, :workshop_messages_approval_state,
          check: "approval_state IS NULL OR approval_state IN ('pending', 'approved', 'declined')"
        )
      )

      create table(:workshop_files) do
        add(:message_id, references(:workshop_messages, on_delete: :delete_all))
        add(:content_type, :text, null: false)
        add(:size, :integer, null: false)
        add(:width, :integer, null: false)
        add(:height, :integer, null: false)
        add(:bytes, :binary, null: false)
        add(:inserted_at, :utc_datetime_usec, null: false)
      end

      create(index(:workshop_files, [:message_id]))
      create(index(:workshop_files, [:inserted_at]))

      create table(:workshop_reads, primary_key: false) do
        add(:user_id, references(:users, type: :uuid, on_delete: :delete_all), primary_key: true)
        add(:thread_id, references(:workshop_threads, on_delete: :delete_all), primary_key: true)
        add(:last_read_message_id, :bigint, null: false)
      end
    end
  end

  defmodule AddWorkshopCardSpent do
    @moduledoc false
    use Ecto.Migration

    def change do
      alter table(:workshop_messages) do
        add(:spent_at, :utc_datetime_usec)
      end
    end
  end

  defmodule AddWorkshopCardWithdrawn do
    @moduledoc false
    use Ecto.Migration

    def up do
      alter table(:workshop_messages) do
        add(:withdrawn_at, :utc_datetime_usec)
      end

      drop(constraint(:workshop_messages, :workshop_messages_approval_state))

      create(
        constraint(:workshop_messages, :workshop_messages_approval_state,
          check:
            "approval_state IS NULL OR approval_state IN ('pending', 'approved', 'declined', 'withdrawn')"
        )
      )
    end

    def down, do: :ok
  end

  defmodule CreateWorkshopReleases do
    @moduledoc false
    use Ecto.Migration

    def change do
      create table(:workshop_releases) do
        add(:version, :text, null: false)
        add(:number, :bigint, null: false)
        add(:sha, :text, null: false)
        add(:body, :text, null: false)
        add(:thread_ids, {:array, :bigint}, null: false, default: [])
        add(:shipped_at, :utc_datetime_usec, null: false)
        add(:inserted_at, :utc_datetime_usec, null: false)
        add(:updated_at, :utc_datetime_usec, null: false)
      end

      create(unique_index(:workshop_releases, [:version]))
      create(unique_index(:workshop_releases, [:number]))

      create(
        constraint(:workshop_releases, :workshop_releases_sha, check: "sha ~ '^[0-9a-f]{40}$'")
      )

      create(
        constraint(:workshop_releases, :workshop_releases_version, check: "version ~ '^v[0-9]+$'")
      )
    end
  end

  def all do
    [
      {1, AddUsersWorkshopRole},
      {2, CreateWorkshop},
      {3, AddWorkshopCardSpent},
      {4, AddWorkshopCardWithdrawn},
      {5, CreateWorkshopReleases}
    ]
  end
end

defmodule Workshop.MigrationRepo do
  @moduledoc false
  use Ecto.Repo, otp_app: :workshop, adapter: Ecto.Adapters.Postgres
end

defmodule Workshop.UsersMigration do
  @moduledoc false
  use Ecto.Migration

  def change do
    execute("CREATE EXTENSION IF NOT EXISTS citext", "SELECT 1")

    create table(:users, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :name, :citext
    end

    create unique_index(:users, [:name])
  end
end

defmodule Workshop.LibraryMigration do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 1)
  def down, do: Workshop.Migration.down(version: 1)
end

defmodule Workshop.LibraryMigrationV2 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 2)
  def down, do: Workshop.Migration.down(version: 2)
end

defmodule Workshop.LibraryMigrationV3 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 3)
  def down, do: Workshop.Migration.down(version: 3)
end

defmodule Workshop.LibraryMigrationV4 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 4)
  def down, do: Workshop.Migration.down(version: 4)
end

defmodule Workshop.LibraryMigrationV5 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 5)
  def down, do: Workshop.Migration.down(version: 5)
end

defmodule Workshop.LibraryMigrationV6 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 6)
  def down, do: Workshop.Migration.down(version: 6)
end

defmodule Workshop.LibraryMigrationV7 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 7)
  def down, do: Workshop.Migration.down(version: 7)
end

defmodule Workshop.LibraryMigrationV8 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 8)
  def down, do: Workshop.Migration.down(version: 8)
end

defmodule Workshop.LibraryMigrationV9 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 9)
  def down, do: Workshop.Migration.down(version: 9)
end

defmodule Workshop.LibraryMigrationV10 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 10)
  def down, do: Workshop.Migration.down(version: 10)
end

defmodule Workshop.AdoptMigration do
  @moduledoc false
  # A host that made v1's tables itself: adopt them, and never reverse.
  use Ecto.Migration
  def up, do: Workshop.Migration.adopt()
  def down, do: :ok
end

defmodule Workshop.LibraryMigrationDropData do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 1)
  def down, do: Workshop.Migration.down(version: 1, drop_data: true)
end

defmodule Workshop.LibraryMigrationV5DropData do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 5)
  def down, do: Workshop.Migration.down(version: 5, drop_data: true)
end

defmodule Workshop.LibraryMigrationV7DropData do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 7)
  def down, do: Workshop.Migration.down(version: 7, drop_data: true)
end

defmodule Workshop.LibraryMigrationV10DropData do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 10)
  def down, do: Workshop.Migration.down(version: 10, drop_data: true)
end

defmodule Workshop.LibraryMigrationV11 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 11)
  def down, do: Workshop.Migration.down(version: 11)
end

defmodule Workshop.LibraryMigrationV11DropData do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 11)
  def down, do: Workshop.Migration.down(version: 11, drop_data: true)
end

defmodule Workshop.LibraryMigrationV12 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 12)
  def down, do: Workshop.Migration.down(version: 12)
end

defmodule Workshop.LibraryMigrationV12DropData do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 12)
  def down, do: Workshop.Migration.down(version: 12, drop_data: true)
end

defmodule Workshop.LibraryMigrationV13 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 13)
  def down, do: Workshop.Migration.down(version: 13)
end

defmodule Workshop.LibraryMigrationV14 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 14)
  def down, do: Workshop.Migration.down(version: 14)
end

defmodule Workshop.LibraryMigrationV15 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 15)
  def down, do: Workshop.Migration.down(version: 15)
end

defmodule Workshop.LibraryMigrationV16 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 16)
  def down, do: Workshop.Migration.down(version: 16)
end

defmodule Workshop.LibraryMigrationV17 do
  @moduledoc false
  use Ecto.Migration
  def up, do: Workshop.Migration.up(version: 17)
  def down, do: Workshop.Migration.down(version: 17)
end
