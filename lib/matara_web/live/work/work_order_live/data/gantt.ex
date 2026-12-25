defmodule MataraWeb.Work.WorkOrderLive.Data.Gantt do
  @moduledoc false

  def build(work_order, timesheets, work_plans, station_names) do
    %{
      now: if(!work_order.root_work_item.ended_at, do: unix_ms(DateTime.utc_now())),
      items:
        Enum.map(
          work_order.work_items,
          &item(&1, timesheets[&1.id], work_plans[&1.id], station_names)
        )
    }
  end

  defp item(work_item, timesheet, work_plan, station_names) do
    %{
      id: to_string(work_item.id),
      parentId: work_item.parent_id && to_string(work_item.parent_id),
      partId: work_plan && work_plan.contributes_to_work_part_id,
      title: work_item.title,
      stationId: work_item.station_id,
      station: station_names[work_item.station_id],
      createdAt: unix_ms(work_item.created_at),
      endedAt: unix_ms(work_item.ended_at),
      turns: turns(timesheet),
      parts: parts(work_plan)
    }
  end

  defp turns(nil), do: []

  defp turns(timesheet) do
    for %{kind: :turn} = line <- timesheet.lines,
        do: %{from: unix_ms(line.started_at), to: unix_ms(line.ended_at)}
  end

  defp parts(nil), do: []

  defp parts(work_plan) do
    for part <- work_plan.parts,
        do: %{
          id: part.id,
          key: part.key,
          title: part.title,
          state: part.state,
          dependsOn: part.depends_on,
          startedAt: unix_ms(part.started_at),
          endedAt: unix_ms(part.ended_at)
        }
  end

  defp unix_ms(nil), do: nil
  defp unix_ms(at), do: DateTime.to_unix(at, :millisecond)
end
