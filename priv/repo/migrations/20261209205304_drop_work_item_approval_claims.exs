defmodule Matara.Repo.Migrations.DropWorkItemApprovalClaims do
  use Ecto.Migration

  def up do
    drop table(:work_item_approval_claims)

    alter table(:work_item_approval_requests) do
      remove :runner_session_id
    end
  end

  def down do
    create table(:work_item_approval_claims, primary_key: false) do
      add :work_item_id, :uuid, primary_key: true
      add :runner_session_id, :uuid
      add :run, :bigint
      add :epoch, :bigint, null: false
      add :claimed_at, :utc_datetime_usec, null: false
    end

    alter table(:work_item_approval_requests) do
      add :runner_session_id, :uuid
    end
  end
end
