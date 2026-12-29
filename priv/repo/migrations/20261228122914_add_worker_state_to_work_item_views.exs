defmodule Matara.Repo.Migrations.AddWorkerStateToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :worker_reference, :text
      add :worker_state, :string
      add :worker_state_changed_at, :utc_datetime_usec
    end
  end
end
