defmodule Matara.Repo.Migrations.CreatePlanningWorkParts do
  use Ecto.Migration

  def change do
    create table(:planning_work_parts) do
      add :work_plan_id, references(:planning_work_plans, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :key, :string, null: false
      add :title, :text, null: false
      add :state, :string, null: false
      add :depends_on, {:array, :string}, null: false
      add :started_at, :utc_datetime
      add :ended_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:planning_work_parts, [:work_plan_id, :key])
  end
end
