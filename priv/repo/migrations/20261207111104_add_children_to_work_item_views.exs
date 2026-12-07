defmodule Matara.Repo.Migrations.AddChildrenToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :parent_id, :uuid
      add :customer_station_id, :uuid
    end

    create index(:work_item_views, [:parent_id])
  end
end
