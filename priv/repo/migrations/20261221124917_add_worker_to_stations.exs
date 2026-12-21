defmodule Matara.Repo.Migrations.AddWorkerToStations do
  use Ecto.Migration

  @ducktory ~s({"llm": {"harness": {"ducktory": {}}, "workbench": null}})

  def up do
    alter table(:stations) do
      add :worker, :map, null: false, default: fragment("'#{@ducktory}'::jsonb")
    end

    alter table(:stations) do
      modify :worker, :map, null: false, default: nil
    end
  end

  def down do
    alter table(:stations) do
      remove :worker
    end
  end
end
