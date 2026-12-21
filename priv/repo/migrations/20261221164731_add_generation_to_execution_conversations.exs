defmodule Matara.Repo.Migrations.AddGenerationToExecutionConversations do
  use Ecto.Migration

  def change do
    alter table(:execution_conversations) do
      add :generation, :integer, null: false, default: 0
    end
  end
end
