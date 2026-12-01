defmodule Matara.Repo.Migrations.BindRunnerTokensToLaunch do
  use Ecto.Migration

  def change do
    alter table(:access_tokens) do
      add :run, :bigint
    end
  end
end
