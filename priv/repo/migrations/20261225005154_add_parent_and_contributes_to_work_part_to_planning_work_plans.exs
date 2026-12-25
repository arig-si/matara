defmodule Matara.Repo.Migrations.AddParentAndContributesToWorkPartToPlanningWorkPlans do
  use Ecto.Migration

  def change do
    alter table(:planning_work_plans) do
      add :parent_work_item_id, :uuid
      add :contributes_to_work_part_id, references(:planning_work_parts, on_delete: :nilify_all)
    end
  end
end
