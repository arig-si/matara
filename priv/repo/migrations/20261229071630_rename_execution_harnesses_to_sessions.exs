defmodule Matara.Repo.Migrations.RenameExecutionHarnessesToSessions do
  use Ecto.Migration

  def change do
    rename table(:execution_harnesses), to: table(:execution_sessions)
    rename table(:execution_sessions), :session_started_at, to: :started_at

    rename index(:execution_sessions, [:work_item_id],
             name: :execution_harnesses_work_item_id_index
           ),
           to: :execution_sessions_work_item_id_index

    rename table(:execution_session_messages), :harness_id, to: :session_id
    rename table(:execution_acp_links), :session_id, to: :acp_session_id
    rename table(:execution_acp_links), :harness_id, to: :session_id
    rename table(:llm_workers), :harness_id, to: :session_id

    rename index(:llm_workers, [:session_id], name: :llm_workers_harness_id_index),
      to: :llm_workers_session_id_index
  end
end
