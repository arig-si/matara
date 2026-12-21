defmodule Matara.Repo.Migrations.WidenExecutionWorkbenchColumns do
  use Ecto.Migration

  def change do
    alter table(:execution_workbenches) do
      modify :offer, :string, size: 256, null: false, from: {:string, null: false}
      modify :reference, :string, size: 1_000, from: :string
    end
  end
end
