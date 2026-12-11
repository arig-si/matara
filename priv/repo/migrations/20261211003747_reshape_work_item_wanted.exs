defmodule Matara.Repo.Migrations.ReshapeWorkItemWanted do
  use Ecto.Migration

  def change do
    alter table(:work_item_wanted) do
      remove :hold, :text
      remove :hold_detail, :text
      remove :run, :bigint, null: false, default: 0
      remove :detail, :text
    end
  end
end
