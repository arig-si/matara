defmodule Matara.Repo.Migrations.CreateWpWorkbenchProviders do
  use Ecto.Migration

  def change do
    create table(:wp_workbench_providers) do
      add :name, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:wp_workbench_providers, [:name])
  end
end
