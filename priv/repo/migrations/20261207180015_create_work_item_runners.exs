defmodule Matara.Repo.Migrations.CreateWorkItemRunners do
  use Ecto.Migration

  def change do
    create table(:work_item_runners, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :run, :bigint, null: false, default: 0
      add :heard, :map
      add :direct_heartbeat, :boolean, null: false, default: false
      add :parked, :map
      add :actual, :map
      add :session, :map
      add :setup_output_ciphertext, :text
    end

    create index(:work_item_runners, [:work_order_id])
  end
end
