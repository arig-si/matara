defmodule Matara.Repo.Migrations.CreateExecutionHarnesses do
  use Ecto.Migration

  def change do
    create table(:execution_harnesses, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_item_id, :uuid, null: false
      add :workbench_id, :uuid, null: false
      add :instructions, :text
      add :prompt, :text
      add :version, :integer, null: false, default: 0
      add :lost_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:execution_harnesses, [:work_item_id], where: "lost_at IS NULL")

    execute "DELETE FROM execution_workbenches", ""

    alter table(:execution_acp_links) do
      add :harness_id, references(:execution_harnesses, type: :uuid), null: false
      add :session_started, :boolean, null: false, default: false
      add :written, {:array, :map}, null: false, default: []
      add :tool_call_ids, {:array, :text}, null: false, default: []
    end
  end
end
