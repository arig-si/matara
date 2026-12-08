defmodule Matara.Repo.Migrations.AddTimesToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :created_at, :utc_datetime_usec
      add :state_changed_at, :utc_datetime_usec
    end
  end
end
