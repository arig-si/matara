defmodule Matara.Repo.Migrations.AddOpenBlockersToWorkItemViews do
  use Ecto.Migration

  def change do
    alter table(:work_item_views) do
      add :open_blocker_ids, {:array, :uuid}, null: false, default: []
    end

    execute &fill_open_blocker_ids/0, fn -> :ok end
  end

  defp fill_open_blocker_ids do
    %{rows: rows} =
      repo().query!("""
      SELECT raised.data->>'work_item_id', raised.data->>'blocker_id'
      FROM event_store_events raised
      WHERE raised.event_type = 'blocker.raised' AND NOT EXISTS (
        SELECT 1 FROM event_store_events cleared
        WHERE cleared.event_type = 'blocker.cleared'
          AND cleared.data->>'blocker_id' = raised.data->>'blocker_id'
      )
      """)

    for {item_id, blocker_ids} <- Enum.group_by(rows, &List.first/1, &List.last/1) do
      repo().query!("UPDATE work_item_views SET open_blocker_ids = $1 WHERE id = $2", [
        Enum.map(blocker_ids, &uuid/1),
        uuid(item_id)
      ])
    end
  end

  defp uuid(id), do: id |> TypeID.from_string!() |> TypeID.uuid() |> Ecto.UUID.dump!()
end
