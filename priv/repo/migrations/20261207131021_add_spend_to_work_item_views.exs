defmodule Matara.Repo.Migrations.AddSpendToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :own_spend_nano, :bigint, null: false, default: 0
      add :spent_nano, :bigint, null: false, default: 0
    end
  end
end
