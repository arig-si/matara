defmodule Matara.Repo.Migrations.TrackReturnUploads do
  use Ecto.Migration

  def up do
    create table(:work_return_uploads, primary_key: false) do
      add :work_order_id, :uuid, primary_key: true
      add :work_item_id, :uuid, primary_key: true
      add :attempt, :integer, primary_key: true
      add :sha256, :text, primary_key: true
      add :file_id, references(:files), null: false
      add :status, :text, null: false, default: "staged"
    end

    create unique_index(:work_return_uploads, [:file_id])

    create index(:work_return_uploads, [:work_order_id, :sha256, :file_id],
             where: "status = 'retained'"
           )

    alter table(:work_item_attachment_views) do
      add :bundle, :boolean, null: false, default: false
    end

    flush()
    mark_bundles(nil)

    execute """
    UPDATE work_order_history_entries
    SET detail = jsonb_set(detail, '{attachments}',
      jsonb_path_query_array(detail, '$.attachments[*] ? (@.file_sha256 == null)'))
    WHERE kind = 'returned' AND detail ? 'attachments'
    """

    execute """
    UPDATE work_item_inbox_entries
    SET detail = detail - 'attachments' - 'bundles'
    WHERE kind = 'returned'
    """
  end

  def down do
    alter table(:work_item_attachment_views) do
      remove :bundle
    end

    drop table(:work_return_uploads)
  end

  defp mark_bundles(after_id) do
    %{rows: rows} =
      repo().query!(
        """
        SELECT id, data->>'work_item_id', (data->>'attempt')::int,
               jsonb_array_length(data->'attachments')
        FROM event_store_events
        WHERE event_type = 'work_item.returned' AND jsonb_array_length(data->'bundles') > 0
          AND ($1::uuid IS NULL OR id > $1)
        ORDER BY id LIMIT 1000
        """,
        [after_id]
      )

    for [_id, item, attempt, first_bundle] <- rows do
      item_id = item |> TypeID.from_string!() |> TypeID.uuid_bytes()

      repo().query!(
        """
        UPDATE work_item_attachment_views SET bundle = true
        WHERE work_item_id = $1 AND kind = 'returned' AND attempt = $2 AND position >= $3
        """,
        [item_id, attempt, first_bundle]
      )
    end

    case List.last(rows) do
      nil -> :ok
      [id | _] -> mark_bundles(id)
    end
  end
end
