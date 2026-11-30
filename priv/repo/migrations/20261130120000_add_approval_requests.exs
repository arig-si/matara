defmodule Matara.Repo.Migrations.AddApprovalRequests do
  use Ecto.Migration

  def change do
    alter table(:work_items) do
      add :approval_epoch, :bigint, null: false, default: 0
    end

    create table(:approval_sessions) do
      add :item_id, references(:work_items, on_delete: :delete_all), null: false
      add :runner_session_id, :uuid, null: false
      add :epoch, :bigint
      add :token_id, :uuid, null: false
      add :attempt, :integer, null: false
      add :run, :bigint, null: false
    end

    create unique_index(:approval_sessions, [:item_id, :runner_session_id])
    create unique_index(:approval_sessions, [:item_id, :epoch])

    create table(:approval_requests) do
      add :item_id, references(:work_items, on_delete: :delete_all), null: false
      add :runner_session_id, :uuid, null: false
      add :request_id, :uuid, null: false
      add :attempt, :integer, null: false
      add :run, :bigint, null: false
      add :tool_name, :text, null: false
      add :title, :text, null: false
      add :arguments_json, :text, null: false
      add :reason, :text
      add :offered_actions, {:array, :text}, null: false
      add :state, :text, null: false, default: "waiting"
      add :raised_at, :utc_datetime_usec, null: false
      add :action, :text
      add :answered_by_id, references(:users)
      add :answered_at, :utc_datetime_usec
      add :closed_at, :utc_datetime_usec
      add :close_reason, :text
    end

    create unique_index(:approval_requests, [:item_id, :runner_session_id, :request_id])
    create index(:approval_requests, [:item_id, :id], where: "state = 'waiting'")

    create index(:history_events, [:item_id, :seq],
             where: "kind IN ('approval_request_answered', 'approval_request_closed')",
             name: :history_events_approval_revision_index
           )
  end
end
