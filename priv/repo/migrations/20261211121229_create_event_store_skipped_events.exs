defmodule Matara.Repo.Migrations.CreateEventStoreSkippedEvents do
  use Ecto.Migration

  def change do
    create table(:event_store_skipped_events, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :subscription_id, references(:event_store_subscriptions, type: :bigint), null: false

      add :event_number, :bigint, null: false
      add :error, :text, null: false
      add :failures, :integer, null: false
      add :created_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create unique_index(:event_store_skipped_events, [:subscription_id, :event_number])
  end
end
