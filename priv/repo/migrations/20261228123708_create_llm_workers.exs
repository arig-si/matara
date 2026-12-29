defmodule Matara.Repo.Migrations.CreateLlmWorkers do
  use Ecto.Migration

  def change do
    create table(:llm_workers) do
      add :work_item_id, :uuid, null: false
      add :work_order_id, :uuid, null: false
      add :session_id, :uuid, null: false
      add :heard, :integer, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:llm_workers, [:session_id])
    create index(:llm_workers, [:work_item_id])
    create index(:llm_workers, [:work_order_id], where: "ended_at IS NULL")

    create table(:llm_worker_turns) do
      add :llm_worker_id, references(:llm_workers, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
      add :outcome, :text
      add :error, :text
      add :closing_message, :text

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:llm_worker_turns, [:llm_worker_id, :number])

    create unique_index(:llm_worker_turns, [:llm_worker_id],
             where: "ended_at IS NULL",
             name: :llm_worker_turns_running_index
           )

    create table(:llm_worker_in_turn_messages) do
      add :turn_id, references(:llm_worker_turns, on_delete: :delete_all), null: false
      add :text, :text, null: false
      add :written_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:llm_worker_in_turn_messages, [:turn_id])
  end
end
