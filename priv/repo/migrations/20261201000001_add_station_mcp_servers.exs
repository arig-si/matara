defmodule Matara.Repo.Migrations.AddStationMCPServers do
  use Ecto.Migration

  def change do
    alter table(:stations) do
      add :mcp_servers, {:array, :map}, null: false, default: []
    end
  end
end
