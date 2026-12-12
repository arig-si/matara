defmodule Matara.Repo.Migrations.DropWorkItemRunnerDirectHeartbeat do
  use Ecto.Migration

  def change do
    alter table(:work_item_runners) do
      remove :direct_heartbeat, :boolean, null: false, default: false
    end
  end
end
