defmodule Matara.Repo.Migrations.CreateTimesheets do
  use Ecto.Migration

  def change do
    create table(:timesheets, primary_key: false) do
      add :work_item_id, :uuid, primary_key: true
      add :lines, {:array, :map}, null: false, default: []

      timestamps(type: :utc_datetime_usec)
    end
  end
end
