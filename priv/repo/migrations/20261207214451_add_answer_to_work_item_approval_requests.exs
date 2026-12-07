defmodule Matara.Repo.Migrations.AddAnswerToWorkItemApprovalRequests do
  use Ecto.Migration

  def change do
    alter table(:work_item_approval_requests) do
      add :action, :text
      add :answered_by_user_id, :uuid
      add :answered_at, :utc_datetime_usec
    end

    create index(:work_item_approval_requests, [:work_order_id, :state])
  end
end
