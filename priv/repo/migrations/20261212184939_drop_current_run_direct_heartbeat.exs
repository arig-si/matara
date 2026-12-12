defmodule Matara.Repo.Migrations.DropCurrentRunDirectHeartbeat do
  use Ecto.Migration

  def change do
    alter table(:current_runs) do
      remove :direct_heartbeat, :boolean, null: false, default: false
    end
  end
end
