defmodule Matara.Timesheets.Lines do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Repo
  alias Matara.Timesheets.Events
  alias Matara.Timesheets.Line
  alias Matara.Timesheets.Timesheet

  def list_timesheets(work_order_id) do
    Repo.all(
      from timesheet in Timesheet,
        where: timesheet.work_order_id == ^work_order_id,
        order_by: timesheet.id
    )
  end

  def start(work_order_id, work_item_id, attrs) do
    open_line = get_open_line(work_item_id, attrs.kind)

    if goes_on?(open_line, attrs) do
      :ok
    else
      timesheet =
        Timesheet.changeset(%Timesheet{version: 1}, %{
          work_order_id: work_order_id,
          work_item_id: work_item_id
        })

      Multi.new()
      |> end_line(open_line, attrs.started_at)
      |> Multi.insert(:timesheet, timesheet,
        conflict_target: :work_item_id,
        on_conflict: [inc: [version: 1]],
        returning: true
      )
      |> Multi.insert(:line, &Line.changeset(%Line{timesheet_id: &1.timesheet.id}, attrs))
      |> Repo.transact()
      |> case do
        {:ok, %{timesheet: timesheet}} -> Events.publish(timesheet)
        {:error, _step, changeset, _changes} -> {:error, changeset}
      end
    end
  end

  def finish(work_item_id, kind, at) do
    if open_line = get_open_line(work_item_id, kind) do
      timesheet = from t in Timesheet, where: t.id == ^open_line.timesheet_id, select: t

      Multi.new()
      |> end_line(open_line, at)
      |> Multi.update_all(:timesheet, timesheet, inc: [version: 1])
      |> Repo.transact()
      |> case do
        {:ok, %{timesheet: {1, [timesheet]}}} -> Events.publish(timesheet)
        {:error, _step, changeset, _changes} -> {:error, changeset}
      end
    else
      :ok
    end
  end

  defp get_open_line(work_item_id, kind) do
    Repo.one(
      from line in Line,
        join: timesheet in assoc(line, :timesheet),
        where: timesheet.work_item_id == ^work_item_id,
        where: line.kind == ^kind and is_nil(line.ended_at)
    )
  end

  defp goes_on?(%Line{kind: :workbench_wait, reason: reason}, %{reason: reason}), do: true
  defp goes_on?(_open_line, _attrs), do: false

  defp end_line(multi, nil, _at), do: multi

  defp end_line(multi, open_line, at),
    do: Multi.update(multi, :ended, Line.changeset(open_line, %{ended_at: at}))
end
