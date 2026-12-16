defmodule Matara.Repo.Migrations.RegisterWorkbenchProviders do
  use Ecto.Migration

  def change do
    create table(:workbench_providers) do
      add :name, :string, null: false
      add :key_digest, :binary, null: false
      add :credential_id, :uuid, null: false
    end

    create unique_index(:workbench_providers, [:name])
    create unique_index(:workbench_providers, [:credential_id])

    create table(:workbench_provider_grants, primary_key: false) do
      add :provider_id, references(:workbench_providers, on_delete: :delete_all),
        primary_key: true

      add :floor_id, references(:floors, on_delete: :delete_all), primary_key: true
    end

    create index(:workbench_provider_grants, [:floor_id])
  end
end
