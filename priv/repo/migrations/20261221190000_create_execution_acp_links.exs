defmodule Matara.Repo.Migrations.CreateExecutionAcpLinks do
  use Ecto.Migration

  def change do
    create table(:execution_acp_links, primary_key: false) do
      add :workbench_id,
          references(:execution_workbenches, type: :uuid, on_delete: :delete_all),
          primary_key: true

      add :work_item_id, :uuid, null: false
      add :handshake_state, :string, null: false, default: "not_started"
      add :session_id, :string
      add :received, :bigint, null: false, default: 0
      add :sent, :bigint, null: false, default: 0
      add :turns, :integer, null: false, default: 0
      add :next_request, :bigint, null: false, default: 1
      add :request_id, :bigint
      add :request_kind, :string
      add :pending_tools, :map, null: false, default: %{}
      add :reported_nano, :bigint, null: false, default: 0
      add :stops, {:array, :bigint}, null: false, default: []
      add :resumable, :boolean, null: false, default: false
      add :system_in_prompt, :boolean, null: false, default: false
      add :session_capabilities, :map, null: false, default: %{}
      add :generation, :integer, null: false, default: 0
      add :lock_version, :integer, null: false, default: 1

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:execution_acp_links, [:work_item_id])

    create table(:execution_retransmission_buffer, primary_key: false) do
      add :workbench_id,
          references(:execution_acp_links,
            column: :workbench_id,
            type: :uuid,
            on_delete: :delete_all
          ),
          primary_key: true

      add :seq, :bigint, primary_key: true
      add :line, :text, null: false
    end
  end
end
