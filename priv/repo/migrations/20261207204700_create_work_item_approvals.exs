defmodule Matara.Repo.Migrations.CreateWorkItemApprovals do
  use Ecto.Migration

  def change do
    create table(:work_item_approval_claims, primary_key: false) do
      add :work_item_id, :uuid, primary_key: true
      add :runner_session_id, :uuid
      add :run, :bigint
      add :epoch, :bigint, null: false
      add :claimed_at, :utc_datetime_usec, null: false
    end

    create table(:work_item_approval_requests, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("uuidv7()")
      add :work_item_id, :uuid, null: false
      add :work_order_id, :uuid, null: false
      add :runner_session_id, :uuid, null: false
      add :request_id, :uuid, null: false
      add :attempt, :integer, null: false
      add :run, :bigint
      add :tool_name, :text, null: false
      add :title, :text, null: false
      add :arguments_json, :text, null: false
      add :reason, :text
      add :offered_actions, {:array, :text}, null: false
      add :state, :text, null: false
      add :raised_at, :utc_datetime_usec, null: false
      add :closed_at, :utc_datetime_usec
      add :close_reason, :text
    end

    create unique_index(:work_item_approval_requests, [:work_item_id, :request_id])
    create index(:work_item_approval_requests, [:work_item_id, :state])
  end
end
