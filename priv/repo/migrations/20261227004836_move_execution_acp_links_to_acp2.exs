defmodule Matara.Repo.Migrations.MoveExecutionAcpLinksToAcp2 do
  use Ecto.Migration

  def change do
    alter table(:execution_acp_links) do
      remove :handshake_state, :string, null: false, default: "not_started"
      remove :next_request, :bigint, null: false, default: 1
      remove :request_id, :bigint
      remove :request_kind, :string
      remove :pending_tools, :map, null: false, default: %{}
      remove :resumable, :boolean, null: false, default: false
      remove :session_capabilities, :map, null: false, default: %{}
      add :client, :map
      add :ready, :boolean, null: false, default: false
      add :prompting, :boolean, null: false, default: false
    end
  end
end
