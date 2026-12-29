defmodule Matara.Repo.Migrations.CreateExecutionSessions do
  use Ecto.Migration

  def change do
    create table(:execution_sessions, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_item_id, :uuid, null: false
      add :workbench_id, :uuid, null: false
      add :instructions, :text
      add :prompt, :text
      add :version, :integer, null: false, default: 0
      add :state, :text, null: false, default: "starting"
      add :runs, :integer, null: false, default: 0
      add :outcome, :text
      add :error, :text
      add :lost_because, :text
      add :started_at, :utc_datetime_usec
      add :running_at, :utc_datetime_usec
      add :idle_at, :utc_datetime_usec
      add :lost_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:execution_sessions, [:work_item_id], where: "lost_at IS NULL")

    create table(:execution_session_messages, primary_key: false) do
      add :session_id, references(:execution_sessions, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :number, :integer, primary_key: true
      add :run, :integer, null: false
      add :final, :boolean, null: false
      add :text, :text, null: false
      add :written_at, :utc_datetime_usec, null: false
    end

    execute "DELETE FROM execution_workbenches", ""

    rename table(:execution_acp_links), :session_id, to: :acp_session_id

    alter table(:execution_acp_links) do
      add :session_id, references(:execution_sessions, type: :uuid), null: false
      add :session_started, :boolean, null: false, default: false
      add :written, {:array, :map}, null: false, default: []
      add :tool_call_ids, {:array, :text}, null: false, default: []
    end
  end
end
