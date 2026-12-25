defmodule Matara.Repo.Migrations.AddParentAndMarkedPartToPlanningWorkPlans do
  use Ecto.Migration

  def change do
    alter table(:planning_work_plans) do
      add :parent_work_item_id, :uuid
      add :marked_work_part_id, references(:planning_work_parts, on_delete: :nilify_all)
    end
  end
end
