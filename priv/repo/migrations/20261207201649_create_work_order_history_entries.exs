defmodule Matara.Repo.Migrations.CreateWorkOrderHistoryEntries do
  use Ecto.Migration

  def change do
    create table(:work_order_history_entries, primary_key: false) do
      add :seq, :bigserial, primary_key: true
      add :work_order_id, :uuid, null: false
      add :work_item_id, :uuid, null: false
      add :at, :utc_datetime_usec, null: false
      add :kind, :text, null: false
      add :actor, :map, null: false
      add :from_state, :text
      add :to_state, :text
      add :detail, :map, null: false, default: %{}
    end

    create index(:work_order_history_entries, [:work_order_id, :seq])
    create index(:work_order_history_entries, [:work_item_id, :seq])
  end
end
