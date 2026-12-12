defmodule Matara.Repo.Migrations.DropWorkItemWanted do
  use Ecto.Migration

  def up do
    execute """
    DELETE FROM event_store_skipped_events
    WHERE subscription_id IN (SELECT id FROM event_store_subscriptions WHERE name = 'work_item_wanted')
    """

    execute "DELETE FROM event_store_subscriptions WHERE name = 'work_item_wanted'"

    drop table(:work_item_wanted_asks)
    drop table(:work_item_wanted)
  end

  def down do
    create table(:work_item_wanted, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :parent_id, :uuid
      add :state, :text, null: false
      add :paused_above, :boolean, null: false, default: false
      add :value, :text, null: false
      add :ask_id, :uuid
      add :reason, :text
      add :since, :utc_datetime_usec, null: false
    end

    create index(:work_item_wanted, [:parent_id])

    create table(:work_item_wanted_asks, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_item_id, :uuid, null: false
      add :position, :bigint, null: false
    end

    create index(:work_item_wanted_asks, [:work_item_id])
  end
end
