defmodule Matara.Timesheets.Lines do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Repo
  alias Matara.Timesheets.Events
  alias Matara.Timesheets.Line
  alias Matara.Timesheets.Timesheet

  def create_line(%Timesheet{} = timesheet, attrs) do
    open_line = get_open_line(timesheet, attrs.kind)

    if goes_on?(open_line, attrs) do
      :ok
    else
      Multi.new()
      |> end_open_line(open_line, attrs.started_at)
      |> Multi.update_all(:timesheet, query(timesheet), inc: [version: 1])
      |> Multi.insert(:line, Line.changeset(%Line{timesheet_id: timesheet.id}, attrs))
      |> Repo.transact()
      |> case do
        {:ok, %{timesheet: {1, [timesheet]}}} -> Events.publish(timesheet)
        {:error, _step, changeset, _changes} -> {:error, changeset}
      end
    end
  end

  def end_line(%Timesheet{} = timesheet, kind, at) do
    if open_line = get_open_line(timesheet, kind) do
      Multi.new()
      |> end_open_line(open_line, at)
      |> Multi.update_all(:timesheet, query(timesheet), inc: [version: 1])
      |> Repo.transact()
      |> case do
        {:ok, %{timesheet: {1, [timesheet]}}} -> Events.publish(timesheet)
        {:error, _step, changeset, _changes} -> {:error, changeset}
      end
    else
      :ok
    end
  end

  defp query(timesheet), do: from(t in Timesheet, where: t.id == ^timesheet.id, select: t)

  defp get_open_line(timesheet, kind) do
    Repo.one(
      from line in Ecto.assoc(timesheet, :lines),
        where: line.kind == ^kind and is_nil(line.ended_at)
    )
  end

  defp goes_on?(%Line{kind: :workbench_wait, ended_at: nil, reason: reason}, %{
         kind: :workbench_wait,
         reason: reason
       }), do: true

  defp goes_on?(_line, _attrs), do: false

  defp end_open_line(multi, nil, _at), do: multi

  defp end_open_line(multi, open_line, at),
    do: Multi.update(multi, :ended, Line.changeset(open_line, %{ended_at: at}))
end
