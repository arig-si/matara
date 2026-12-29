defmodule Matara.Repo.Migrations.StoreTurnStateOnExecutionAcpLinks do
  use Ecto.Migration

  def change do
    alter table(:execution_acp_links) do
      remove :prompting, :boolean, null: false, default: false
      add :turn_state, :string, null: false, default: "idle"
      add :failed_turns, :integer, null: false, default: 0
      add :turn_failure, :text
    end
  end
end
