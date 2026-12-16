defmodule Matara.Repo.Migrations.CreateWorkbenchProviders do
  use Ecto.Migration

  def change do
    create table(:workbench_providers) do
      add :name, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:workbench_providers, [:name])
  end
end
