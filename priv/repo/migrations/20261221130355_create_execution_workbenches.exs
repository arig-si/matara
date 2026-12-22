defmodule Matara.Repo.Migrations.CreateExecutionWorkbenches do
  use Ecto.Migration

  def change do
    create table(:execution_workbenches, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_item_id, :uuid, null: false

      add :provider_id, references(:wp_workbench_providers, on_delete: :delete_all), null: false

      add :offer, :string, null: false
      add :state, :string, null: false
      add :reference, :string
      add :message, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:execution_workbenches, [:work_item_id])
    create index(:execution_workbenches, [:provider_id, :offer])
  end
end
