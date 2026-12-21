defmodule Matara.Repo.Migrations.CascadeExecutionConversationsFromWorkbenches do
  use Ecto.Migration

  def up do
    execute """
    DELETE FROM execution_conversations
    WHERE workbench_id NOT IN (SELECT id FROM execution_workbenches)
    """

    execute """
    ALTER TABLE execution_conversations
    ADD CONSTRAINT execution_conversations_workbench_id_fkey
    FOREIGN KEY (workbench_id) REFERENCES execution_workbenches (id) ON DELETE CASCADE
    """
  end

  def down do
    execute "ALTER TABLE execution_conversations DROP CONSTRAINT execution_conversations_workbench_id_fkey"
  end
end
