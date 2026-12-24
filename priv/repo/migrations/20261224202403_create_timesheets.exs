defmodule Matara.Repo.Migrations.CreateTimesheets do
  use Ecto.Migration

  def change do
    create table(:timesheets) do
      add :work_item_id, :uuid, null: false
      add :version, :integer, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:timesheets, [:work_item_id])
  end
end
