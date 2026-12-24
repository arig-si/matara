defmodule Matara.Repo.Migrations.CreatePlanningWorkPlans do
  use Ecto.Migration

  def change do
    create table(:planning_work_plans) do
      add :work_order_id, :uuid, null: false
      add :work_item_id, :uuid, null: false
      add :lock_version, :integer, null: false, default: 1

      timestamps(type: :utc_datetime)
    end

    create index(:planning_work_plans, [:work_order_id])
    create unique_index(:planning_work_plans, [:work_item_id])
  end
end
