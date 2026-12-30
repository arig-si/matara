defmodule Matara.Repo.Migrations.RetireWorkItemAttachmentsSubscription do
  use Ecto.Migration

  def up do
    pending =
      repo().query!("""
      SELECT 1
      FROM event_store_subscriptions items
      LEFT JOIN event_store_subscriptions attachments
        ON attachments.partition_stream_id = items.partition_stream_id
        AND attachments.name = 'work_item_attachments'
      JOIN event_store_stream_events link ON link.stream_id = items.partition_stream_id
      JOIN event_store_events event ON event.id = link.event_id
      WHERE items.name = 'work_items'
        AND link.stream_version > coalesce(attachments.last_seen, 0)
        AND link.stream_version <= items.last_seen
        AND event.event_type IN ('work_item.created', 'work_item.returned')
        AND (event.data->'attachments' <> '[]' OR event.data->'bundles' <> '[]')
      LIMIT 1
      """)

    if pending.num_rows > 0 do
      raise Ecto.MigrationError,
        message:
          "Run the previous Matara version until work_item_attachments catches up with work_items, then retry the upgrade."
    end

    execute "DELETE FROM event_store_subscriptions WHERE name = 'work_item_attachments'"
  end

  def down, do: :ok
end
