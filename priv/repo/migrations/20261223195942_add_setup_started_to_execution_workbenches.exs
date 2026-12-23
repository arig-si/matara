defmodule Matara.Repo.Migrations.AddSetupStartedToExecutionWorkbenches do
  use Ecto.Migration

  def change do
    alter table(:execution_workbenches) do
      add :setup_started, :boolean, null: false, default: false
    end
  end
end
