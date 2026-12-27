defmodule Matara.Repo.Migrations.CreateLlmWorkers do
  use Ecto.Migration

  def change do
    create table(:llm_workers) do
      add :work_item_id, :uuid, null: false
      add :work_order_id, :uuid, null: false
      add :session_id, :uuid
      add :session_version, :integer, null: false, default: 0
      add :state, :string, null: false
      add :opening, :string
      add :failed_turns, :integer, null: false, default: 0
      add :failure_reason, :string
      add :failure_detail, :text
      add :ended_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:llm_workers, [:work_item_id])
    create unique_index(:llm_workers, [:session_id])
    create index(:llm_workers, [:work_order_id])
  end
end
