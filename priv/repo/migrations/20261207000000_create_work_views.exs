defmodule Matara.Repo.Migrations.CreateWorkViews do
  use Ecto.Migration

  def change do
    create table(:work_order_views, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :floor_id, :uuid, null: false
      add :revision_id, :uuid, null: false
      add :customer_id, :uuid
      add :due_on, :date
      add :status, :text, null: false
      add :submitted_by_user_id, :uuid
      add :root_work_item_id, :uuid
    end

    create index(:work_order_views, [:floor_id])
    create index(:work_order_views, [:root_work_item_id])

    create table(:work_item_views, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :station_id, :uuid, null: false
      add :title, :text, null: false
      add :request, :text, null: false
      add :acceptance, :text
      add :profile, :text
      add :budget_nano, :bigint, null: false
    end

    create index(:work_item_views, [:work_order_id])
  end
end
