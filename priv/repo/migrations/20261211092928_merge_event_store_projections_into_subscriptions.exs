defmodule Matara.Repo.Migrations.MergeEventStoreProjectionsIntoSubscriptions do
  use Ecto.Migration

  def up do
    drop table(:event_store_subscriptions)
    rename_projections_table("event_store_projections", "event_store_subscriptions")
  end

  def down do
    rename_projections_table("event_store_subscriptions", "event_store_projections")

    create table(:event_store_subscriptions, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :partition_stream_id, references(:event_store_streams, type: :bigint), null: false
      add :name, :text, null: false
      add :stream_name, :text
      add :last_seen, :bigint, null: false, default: 0
      add :created_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create unique_index(:event_store_subscriptions, [:partition_stream_id, :name])
  end

  defp rename_projections_table(from, to) do
    execute "ALTER TABLE #{from} RENAME TO #{to}"
    execute "ALTER INDEX #{from}_pkey RENAME TO #{to}_pkey"
    execute "ALTER SEQUENCE #{from}_id_seq RENAME TO #{to}_id_seq"

    execute "ALTER TABLE #{to} RENAME CONSTRAINT #{from}_partition_stream_id_fkey " <>
              "TO #{to}_partition_stream_id_fkey"

    execute "ALTER INDEX #{from}_partition_stream_id_name_index " <>
              "RENAME TO #{to}_partition_stream_id_name_index"
  end
end
