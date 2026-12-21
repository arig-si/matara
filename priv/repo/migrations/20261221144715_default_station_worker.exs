defmodule Matara.Repo.Migrations.DefaultStationWorker do
  use Ecto.Migration

  @ducktory ~s({"llm": {"harness": {"ducktory": {}}, "workbench": null}})

  def up do
    execute "UPDATE stations SET worker = '#{@ducktory}'::jsonb WHERE worker IS NULL"

    alter table(:stations) do
      modify :worker, :map, null: false, default: fragment("'#{@ducktory}'::jsonb")
    end
  end

  def down do
    alter table(:stations) do
      modify :worker, :map, null: true, default: nil
    end
  end
end
