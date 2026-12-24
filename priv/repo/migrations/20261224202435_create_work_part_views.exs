defmodule Matara.Repo.Migrations.CreateWorkPartViews do
  use Ecto.Migration

  def change do
    create table(:work_part_views, primary_key: false) do
      add :work_item_id, :uuid, primary_key: true
      add :key, :text, primary_key: true
      add :position, :integer, null: false
      add :title, :text, null: false
      add :state, :text, null: false
      add :depends_on, {:array, :text}, null: false
    end
  end
end
