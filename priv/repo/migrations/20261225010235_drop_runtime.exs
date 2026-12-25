defmodule Matara.Repo.Migrations.DropRuntime do
  use Ecto.Migration

  def up do
    drop table(:approval_history_entries)
    drop table(:work_item_approval_requests)
    drop table(:work_item_transcript_parts)
    drop table(:current_runs)

    execute """
    DELETE FROM event_store_skipped_events
    WHERE subscription_id IN (
      SELECT id FROM event_store_subscriptions WHERE name = 'work_item_approval_closing'
    )
    """

    execute "DELETE FROM event_store_subscriptions WHERE name = 'work_item_approval_closing'"
  end

  def down, do: :ok
end
