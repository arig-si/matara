defmodule Matara.Repo.Migrations.CreateEventStoreProjections do
  use Ecto.Migration

  def change do
    create table(:event_store_projections, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :partition_stream_id, references(:event_store_streams, type: :bigint), null: false
      add :name, :text, null: false
      add :last_seen, :bigint, null: false, default: 0
      add :created_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create unique_index(:event_store_projections, [:partition_stream_id, :name])
  end
end
