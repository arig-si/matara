defmodule Matara.Repo.Migrations.CreateWorkItemInboxes do
  use Ecto.Migration

  def change do
    create table(:work_item_inboxes, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :parent_id, :uuid
      add :station_id, :uuid, null: false
      add :customer_station_id, :uuid
      add :state, :text, null: false
      add :read_up_to, :bigint, null: false, default: 0
    end

    create table(:work_item_inbox_entries, primary_key: false) do
      add :work_item_id,
          references(:work_item_inboxes, type: :uuid, on_delete: :delete_all),
          primary_key: true

      add :position, :bigint, primary_key: true
      add :text, :text, null: false
    end

    create table(:work_item_inbox_asks, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :asking_work_item_id, :uuid, null: false
      add :asked_station_id, :uuid
    end
  end
end
