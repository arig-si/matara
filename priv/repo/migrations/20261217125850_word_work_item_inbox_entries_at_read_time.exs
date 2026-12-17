defmodule Matara.Repo.Migrations.WordWorkItemInboxEntriesAtReadTime do
  use Ecto.Migration

  def up do
    rebuild_inbox()

    alter table(:work_item_inbox_entries) do
      remove :text
      add :kind, :text, null: false
      add :actor_kind, :text
      add :actor_id, :uuid
      add :from_state, :text, null: false
      add :detail, :map, null: false
    end
  end

  def down do
    rebuild_inbox()

    alter table(:work_item_inbox_entries) do
      remove :kind
      remove :actor_kind
      remove :actor_id
      remove :from_state
      remove :detail
      add :text, :text, null: false
    end
  end

  defp rebuild_inbox do
    execute "DELETE FROM work_item_inbox_entries"
    execute "UPDATE event_store_subscriptions SET last_seen = 0 WHERE name = 'work_item_inbox'"
  end
end
