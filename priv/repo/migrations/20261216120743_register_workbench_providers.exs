defmodule Matara.Repo.Migrations.RegisterWorkbenchProviders do
  use Ecto.Migration

  def change do
    create table(:workbench_providers) do
      add :name, :string, null: false
    end

    create unique_index(:workbench_providers, [:name])

    create table(:workbench_provider_grants, primary_key: false) do
      add :workbench_provider_id, references(:workbench_providers, on_delete: :delete_all),
        primary_key: true

      add :floor_id, references(:floors, on_delete: :delete_all), primary_key: true
    end

    create index(:workbench_provider_grants, [:floor_id])
  end
end
