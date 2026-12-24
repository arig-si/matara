defmodule Matara.Timesheets.Lines do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Repo
  alias Matara.Timesheets.Events
  alias Matara.Timesheets.Line
  alias Matara.Timesheets.Timesheet

  def list_timesheets(work_item_ids) do
    kept =
      from(timesheet in Timesheet, where: timesheet.work_item_id in ^work_item_ids)
      |> Repo.all()
      |> Repo.preload(:lines)
      |> Map.new(&{to_string(&1.work_item_id), &1})

    Enum.map(work_item_ids, &Map.get_lazy(kept, to_string(&1), fn -> Timesheet.empty(&1) end))
  end

  def start(work_item_id, %{kind: kind, started_at: at} = attrs) do
    if goes_on?(work_item_id, attrs) do
      :ok
    else
      Multi.new()
      |> Multi.update_all(:ended, open(work_item_id, kind), set: [ended_at: at])
      |> Multi.insert(:timesheet, Timesheet.first_version(work_item_id), next_version())
      |> Multi.insert(:line, &Line.changeset(%Line{timesheet_id: &1.timesheet.id}, attrs))
      |> save()
    end
  end

  def finish(work_item_id, kind, at) do
    if Repo.exists?(open(work_item_id, kind)) do
      Multi.new()
      |> Multi.update_all(:ended, open(work_item_id, kind), set: [ended_at: at])
      |> Multi.insert(:timesheet, Timesheet.first_version(work_item_id), next_version())
      |> save()
    else
      :ok
    end
  end

  defp save(multi) do
    case Repo.transact(multi) do
      {:ok, %{timesheet: timesheet}} -> Events.publish(timesheet)
      {:error, _step, changeset, _changes} -> {:error, changeset}
    end
  end

  defp next_version,
    do: [conflict_target: :work_item_id, on_conflict: [inc: [version: 1]], returning: true]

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
