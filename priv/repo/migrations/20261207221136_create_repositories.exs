defmodule Matara.Repo.Migrations.CreateRepositories do
  use Ecto.Migration

  def change do
    create table(:repositories, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :text, null: false
      add :floor_id, :uuid, null: false
      add :name, :text, collation: "C", null: false
      add :deliverable, :boolean, null: false, default: false
    end

    create unique_index(:repositories, [:work_order_id, :name])
  end
end
