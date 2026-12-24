defmodule Matara.Repo.Migrations.CreateTimesheets do
  use Ecto.Migration

  def change do
    create table(:timesheets) do
      add :work_order_id, :uuid, null: false
      add :work_item_id, :uuid, null: false
      add :version, :integer, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:timesheets, [:work_order_id])
    create unique_index(:timesheets, [:work_item_id])
  end
end
