defmodule Matara.Repo.Migrations.KeepTheSessionOfAHarness do
  use Ecto.Migration

  def change do
    alter table(:execution_harnesses) do
      add :state, :text, null: false, default: "starting"
      add :runs, :integer, null: false, default: 0
      add :outcome, :text
      add :error, :text
      add :lost_because, :text
      add :session_started_at, :utc_datetime_usec
      add :running_at, :utc_datetime_usec
      add :idle_at, :utc_datetime_usec
    end

    create table(:execution_session_messages, primary_key: false) do
      add :harness_id, references(:execution_harnesses, type: :uuid, on_delete: :delete_all),
        primary_key: true

      add :number, :integer, primary_key: true
      add :run, :integer, null: false
      add :final, :boolean, null: false
      add :text, :text, null: false
      add :written_at, :utc_datetime_usec, null: false
    end

    execute "DELETE FROM llm_workers", ""

    alter table(:llm_worker_turns) do
      add :number, :integer, null: false
    end

    drop index(:llm_worker_turns, [:llm_worker_id])
    create unique_index(:llm_worker_turns, [:llm_worker_id, :number])
  end
end
