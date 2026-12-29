defmodule Matara.Repo.Migrations.ReplacePromptingWithLastTurnOnExecutionAcpLinks do
  use Ecto.Migration

  def change do
    alter table(:execution_acp_links) do
      remove :prompting, :boolean, null: false, default: false
      add :last_turn, :string
    end
  end
end
