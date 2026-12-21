defmodule Matara.Repo.Migrations.DropExecutionWorkbenchesProviderForeignKey do
  use Ecto.Migration

  def up do
    drop constraint(:execution_workbenches, "execution_workbenches_provider_id_fkey")
  end

  def down do
    execute "DELETE FROM execution_workbenches WHERE provider_id NOT IN (SELECT id FROM wp_workbench_providers)"

    alter table(:execution_workbenches) do
      modify :provider_id, references(:wp_workbench_providers, on_delete: :delete_all),
        null: false
    end
  end
end
