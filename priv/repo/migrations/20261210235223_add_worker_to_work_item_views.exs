defmodule Matara.Repo.Migrations.AddWorkerToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :worker, :string
    end

    create index(:work_item_views, [:worker])
  end
end
