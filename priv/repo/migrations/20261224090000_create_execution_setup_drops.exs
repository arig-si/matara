defmodule Matara.Repo.Migrations.CreateExecutionSetupDrops do
  use Ecto.Migration

  def change do
    create table(:execution_setup_drops, primary_key: false) do
      add :work_item_id, :uuid, primary_key: true
      add :count, :integer, null: false
    end
  end
end
