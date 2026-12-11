defmodule Matara.Repo.Migrations.AddStationIdToApprovalRequests do
  use Ecto.Migration

  def change do
    alter table(:work_item_approval_requests) do
      add :station_id, :uuid, null: false
    end
  end
end
