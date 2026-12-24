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

  def start(work_order_id, work_item_id, %{kind: kind, started_at: at} = attrs) do
    if goes_on?(work_item_id, attrs) do
      :ok
    else
      timesheet =
        Timesheet.changeset(%Timesheet{version: 1}, %{
          work_order_id: work_order_id,
          work_item_id: work_item_id
        })

      Multi.new()
      |> Multi.update_all(:ended, open(work_item_id, kind), set: [ended_at: at])
      |> Multi.insert(:timesheet, timesheet,
        conflict_target: :work_item_id,
        on_conflict: [inc: [version: 1]],
        returning: true
      )
      |> Multi.insert(:line, &Line.changeset(%Line{timesheet_id: &1.timesheet.id}, attrs))
      |> save()
    end
  end

  def finish(work_item_id, kind, at) do
    if Repo.exists?(open(work_item_id, kind)) do
      timesheet = from t in Timesheet, where: t.work_item_id == ^work_item_id, select: t

      Multi.new()
      |> Multi.update_all(:ended, open(work_item_id, kind), set: [ended_at: at])
      |> Multi.update_all(:timesheet, timesheet, inc: [version: 1])
      |> save()
    else
      :ok
    end
  end

  defp save(multi) do
    case Repo.transact(multi) do
      {:ok, %{timesheet: {1, [timesheet]}}} -> Events.publish(timesheet)
      {:ok, %{timesheet: timesheet}} -> Events.publish(timesheet)
      {:error, _step, changeset, _changes} -> {:error, changeset}
    end
  end

  defp goes_on?(work_item_id, %{kind: :workbench_wait, reason: reason}),
    do: work_item_id |> open(:workbench_wait) |> where(reason: ^reason) |> Repo.exists?()

  defp goes_on?(_work_item_id, _attrs), do: false

  defp open(work_item_id, kind) do
    from line in Line,
      join: timesheet in assoc(line, :timesheet),
      where: timesheet.work_item_id == ^work_item_id,
      where: line.kind == ^kind and is_nil(line.ended_at)
  end
end
