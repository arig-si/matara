defmodule Matara.Repo.Migrations.ReplaceRunnerHoldsWithBlockers do
  use Ecto.Migration

  def change do
    drop index(:work_item_runners, [:id], name: :work_item_runners_running_index)

    alter table(:work_item_runners) do
      remove :held, :string
      add :blocker, :map
    end

    create index(:work_item_runners, [:id],
             name: :work_item_runners_running_index,
             where: "blocker IS NULL AND actual->>'value' = 'running'"
           )
  end
end
