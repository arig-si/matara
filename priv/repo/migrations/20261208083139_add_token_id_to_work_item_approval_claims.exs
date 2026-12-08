defmodule Matara.Repo.Migrations.AddTokenIdToWorkItemApprovalClaims do
  use Ecto.Migration

  def change do
    alter table(:work_item_approval_claims) do
      add :token_id, :binary_id
    end
  end
end
