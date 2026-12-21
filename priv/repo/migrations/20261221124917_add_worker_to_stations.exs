defmodule Matara.Repo.Migrations.AddWorkerToStations do
  use Ecto.Migration

  def change do
    alter table(:stations) do
      add :worker, :map
    end
  end
end
