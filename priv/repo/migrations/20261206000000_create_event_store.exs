defmodule Matara.Repo.Migrations.CreateEventStore do
  use Ecto.Migration

  def change do
    create table(:event_store_streams, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :stream_name, :text, null: false
      add :partition_stream_id, references(:event_store_streams, type: :bigint)
      add :stream_type, :text
      add :stream_version, :bigint, null: false, default: 0
      add :created_at, :utc_datetime_usec, null: false, default: fragment("now()")
      add :deleted_at, :utc_datetime_usec
    end

    create unique_index(:event_store_streams, [:stream_name])

    create constraint(:event_store_streams, :partition_rows_have_no_partition,
             check: "(stream_name LIKE '$all:%') = (partition_stream_id IS NULL)"
           )

    create table(:event_store_events, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :event_type, :text, null: false
      add :event_version, :integer, null: false, default: 1
      add :data, :jsonb, null: false
      add :metadata, :jsonb, null: false, default: fragment("'{}'::jsonb")
      add :causation_id, :uuid
      add :correlation_id, :uuid
      add :created_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create table(:event_store_stream_events, primary_key: false) do
      add :event_id, references(:event_store_events, type: :uuid), primary_key: true
      add :stream_id, references(:event_store_streams, type: :bigint), primary_key: true
      add :stream_version, :bigint, null: false
      add :original_stream_id, references(:event_store_streams, type: :bigint), null: false
      add :original_stream_version, :bigint, null: false
    end

    create unique_index(:event_store_stream_events, [:stream_id, :stream_version])

    create table(:event_store_subscriptions, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :partition_stream_id, references(:event_store_streams, type: :bigint), null: false
      add :name, :text, null: false
      add :stream_name, :text
      add :last_seen, :bigint, null: false, default: 0
      add :created_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create unique_index(:event_store_subscriptions, [:partition_stream_id, :name])

    execute(
      """
      CREATE FUNCTION event_store_immutable() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION '% is immutable', COALESCE(TG_ARGV[0], TG_TABLE_NAME);
      END;
      $$ LANGUAGE plpgsql
      """,
      "DROP FUNCTION event_store_immutable()"
    )

    for table <- ["event_store_events", "event_store_stream_events"] do
      execute(
        """
        CREATE TRIGGER #{table}_immutable
        BEFORE UPDATE OR DELETE ON #{table}
        FOR EACH ROW EXECUTE FUNCTION event_store_immutable()
        """,
        "DROP TRIGGER #{table}_immutable ON #{table}"
      )
    end

    execute(
      """
      CREATE TRIGGER event_store_streams_partition_immutable
      BEFORE UPDATE OF partition_stream_id ON event_store_streams
      FOR EACH ROW WHEN (OLD.partition_stream_id IS DISTINCT FROM NEW.partition_stream_id)
      EXECUTE FUNCTION event_store_immutable('partition_stream_id')
      """,
      "DROP TRIGGER event_store_streams_partition_immutable ON event_store_streams"
    )
  end
end
