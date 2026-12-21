defmodule Matara.Repo.Migrations.CreateExecutionConversations do
  use Ecto.Migration

  def change do
    create table(:execution_conversations, primary_key: false) do
      add :workbench_id, :uuid, primary_key: true
      add :work_item_id, :uuid, null: false
      add :phase, :string, null: false, default: "start"
      add :intro, :string
      add :session_id, :string
      add :received, :bigint, null: false, default: 0
      add :sent, :bigint, null: false, default: 0
      add :turns, :integer, null: false, default: 0
      add :next_request, :bigint, null: false, default: 1
      add :in_flight, :map
      add :pending_tools, :map, null: false, default: %{}
      add :reported_nano, :bigint, null: false, default: 0
      add :stops, {:array, :bigint}, null: false, default: []
      add :caps, :map, null: false, default: %{}

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:execution_conversations, [:work_item_id])

    create table(:execution_messages, primary_key: false) do
      add :workbench_id, :string, primary_key: true
      add :seq, :bigint, primary_key: true
      add :line, :text, null: false
    end
  end
end
