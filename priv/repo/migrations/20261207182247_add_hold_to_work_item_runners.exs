defmodule Matara.Repo.Migrations.AddHoldToWorkItemRunners do
  use Ecto.Migration

  def change do
    alter table(:work_item_runners) do
      add :held, :string
      add :silences, :integer, null: false, default: 0
    end

    create index(:work_item_runners, [:id],
             name: :work_item_runners_running_index,
             where: "held IS NULL AND actual->>'value' = 'running'"
           )
  end
end
