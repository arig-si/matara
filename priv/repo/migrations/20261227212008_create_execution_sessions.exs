defmodule Matara.Repo.Migrations.CreateExecutionSessions do
  use Ecto.Migration

  def up do
    create table(:execution_sessions, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :floor_id, :uuid, null: false
      add :principal, :string, null: false
      add :harness, :string, null: false
      add :settings, :map, null: false
      add :requires, :map, null: false
      add :instructions, :text, null: false
      add :setup, :text
      add :env, :map, null: false
      add :extensions, :map, null: false
      add :context, :map, null: false
      add :prompt, :text
      add :version, :integer, null: false, default: 0
      add :close_requested_at, :utc_datetime_usec
      add :closed_at, :utc_datetime_usec
      add :failure_reason, :string
      add :failure_detail, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:execution_sessions, [:principal], where: "closed_at IS NULL")

    execute "DELETE FROM execution_workbenches"

    alter table(:execution_workbenches) do
      remove :work_item_id
      add :session_id, references(:execution_sessions, type: :uuid), null: false
    end

    create unique_index(:execution_workbenches, [:session_id])

    alter table(:execution_acp_links) do
      remove :work_item_id
      add :written, {:array, :map}, null: false, default: []
      add :tool_call_ids, {:array, :text}, null: false, default: []
    end
  end

  def down do
    execute "DELETE FROM execution_workbenches"

    alter table(:execution_acp_links) do
      remove :written
      remove :tool_call_ids
      add :work_item_id, :uuid, null: false
    end

    create unique_index(:execution_acp_links, [:work_item_id])

    alter table(:execution_workbenches) do
      remove :session_id
      add :work_item_id, :uuid, null: false
    end

    create unique_index(:execution_workbenches, [:work_item_id])
    drop table(:execution_sessions)
  end
end
