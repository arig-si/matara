defmodule Matara.Repo.Migrations.CreateWorkbenchProviderGrants do
  use Ecto.Migration

  def change do
    create table(:workbench_provider_grants) do
      add :workbench_provider_id, references(:workbench_providers, on_delete: :delete_all),
        null: false

      add :floor_id, references(:floors, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:workbench_provider_grants, [:workbench_provider_id, :floor_id])
    create index(:workbench_provider_grants, [:floor_id])
  end
end
