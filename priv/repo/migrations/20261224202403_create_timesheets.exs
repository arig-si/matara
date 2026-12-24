defmodule Matara.Repo.Migrations.CreateTimesheets do
  use Ecto.Migration

  def change do
    create table(:timesheets_turns) do
      add :work_item_id, :uuid, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
    end

    create index(:timesheets_turns, [:work_item_id, :started_at])

    create unique_index(:timesheets_turns, [:work_item_id],
             where: "ended_at IS NULL",
             name: :timesheets_turns_open_index
           )

    create table(:timesheets_workbench_waits) do
      add :work_item_id, :uuid, null: false
      add :reason, :text, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
    end

    create index(:timesheets_workbench_waits, [:work_item_id, :started_at])

    create unique_index(:timesheets_workbench_waits, [:work_item_id],
             where: "ended_at IS NULL",
             name: :timesheets_workbench_waits_open_index
           )
  end
end
