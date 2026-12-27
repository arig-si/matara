defmodule Matara.Repo.Migrations.CreateLlmWorkerTurns do
  use Ecto.Migration

  def change do
    create table(:llm_worker_turns) do
      add :llm_worker_id, references(:llm_workers, on_delete: :delete_all), null: false
      add :prompted, :boolean, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
      add :outcome, :string
      add :error, :text
      add :commentary, {:array, :text}, null: false, default: []
      add :closing_message, :text

      timestamps(type: :utc_datetime_usec)
    end

    create index(:llm_worker_turns, [:llm_worker_id])

    create unique_index(:llm_worker_turns, [:llm_worker_id],
             where: "ended_at IS NULL",
             name: :llm_worker_turns_running_index
           )
  end
end
