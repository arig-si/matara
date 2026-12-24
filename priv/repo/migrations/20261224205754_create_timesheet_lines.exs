defmodule Matara.Repo.Migrations.CreateTimesheetLines do
  use Ecto.Migration

  def change do
    create table(:timesheet_lines) do
      add :kind, :string, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
      add :reason, :text

      add :timesheet_id, references(:timesheets, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:timesheet_lines, [:timesheet_id, :started_at])

    create unique_index(:timesheet_lines, [:timesheet_id, :kind],
             where: "ended_at IS NULL",
             name: :timesheet_lines_open_index
           )
  end
end
