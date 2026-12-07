defmodule Matara.Repo.Migrations.CreateAskViews do
  use Ecto.Migration

  def change do
    create table(:ask_views, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :work_item_id, :uuid, null: false
      add :asking_work_item_id, :uuid, null: false
      add :asking_station_id, :uuid, null: false
      add :asked_to_kind, :text, null: false
      add :asked_to_id, :uuid
      add :asked_to_work_item_id, :uuid
      add :text, :text, null: false
      add :wait, :boolean, null: false
      add :regarding_id, :uuid
      add :state, :text, null: false
      add :answer, :text
      add :answered_by_user_id, :uuid
      add :close_reason, :text
    end

    create index(:ask_views, [:work_order_id])
  end
end
