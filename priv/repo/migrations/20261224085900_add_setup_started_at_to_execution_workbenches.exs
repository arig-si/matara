defmodule Matara.Repo.Migrations.AddSetupStartedAtToExecutionWorkbenches do
  use Ecto.Migration

  def change do
    alter table(:execution_workbenches) do
      add :setup_started_at, :utc_datetime_usec
    end
  end
end
