defmodule Matara.Repo.Migrations.AddHandoffAndReviewToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :state, :text, null: false, default: "in_handoff"
      add :attempt, :integer, null: false, default: 1
      add :push_back_count, :integer, null: false, default: 0
      add :commitment, :text
      add :result, :text
      add :returned_attempt, :integer
    end
  end
end
