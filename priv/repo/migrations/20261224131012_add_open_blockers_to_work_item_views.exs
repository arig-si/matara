defmodule Matara.Repo.Migrations.AddOpenBlockersToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :open_blocker_ids, {:array, :uuid}, null: false, default: []
    end

    execute """
            UPDATE work_item_views item SET open_blocker_ids = ARRAY(
              SELECT id FROM blocker_views blocker
              WHERE blocker.work_item_id = item.id AND blocker.cleared_at IS NULL
            )
            """,
            ""
  end
end
