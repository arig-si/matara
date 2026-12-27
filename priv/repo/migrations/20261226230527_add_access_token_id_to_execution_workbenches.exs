defmodule Matara.Repo.Migrations.AddAccessTokenIdToExecutionWorkbenches do
  use Ecto.Migration

  def change do
    alter table(:execution_workbenches) do
      add :access_token_id, :uuid
    end
  end
end
