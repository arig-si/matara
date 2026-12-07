defmodule Matara.Repo.Migrations.AddEndedAtToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :ended_at, :utc_datetime_usec
    end
  end
end
