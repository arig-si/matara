defmodule Matara.Repo.Migrations.CreateWpFloorGrants do
  use Ecto.Migration

  def change do
    create table(:wp_floor_grants) do
      add :workbench_provider_id, references(:wp_workbench_providers, on_delete: :delete_all),
        null: false

      add :floor_id, references(:floors, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:wp_floor_grants, [:workbench_provider_id, :floor_id])
    create index(:wp_floor_grants, [:floor_id])
  end
end
