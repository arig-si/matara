defmodule Matara.Repo.Migrations.ReshapeWorkItemWanted do
  use Ecto.Migration

  def change do
    alter table(:work_item_wanted) do
      remove :hold, :text
      remove :hold_detail, :text
      remove :run, :bigint, null: false, default: 0
      remove :detail, :text
    end

    create table(:work_item_wanted_addressed_asks, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_item_id, :uuid, null: false
      add :position, :bigint, null: false
    end

    create index(:work_item_wanted_addressed_asks, [:work_item_id])
  end
end
