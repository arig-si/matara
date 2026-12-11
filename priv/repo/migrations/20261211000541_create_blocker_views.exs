defmodule Matara.Repo.Migrations.CreateBlockerViews do
  use Ecto.Migration

  def change do
    create table(:blocker_views, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :work_item_id, :uuid, null: false
      add :reason, :text, null: false
      add :detail, :text
      add :raised_by, :text, null: false
      add :raised_at, :utc_datetime_usec, null: false
      add :cleared_by_user_id, :uuid
      add :cleared_by, :text
      add :clear_reason_text_id, :uuid
      add :cleared_at, :utc_datetime_usec
    end

    create index(:blocker_views, [:work_item_id])
    create index(:blocker_views, [:work_order_id])
  end
end
