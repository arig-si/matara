defmodule Matara.Execution.Timekeeping do
  @moduledoc "Tells Timesheets when the agent of a Work Item works and when it waits for a Workbench."

  alias Matara.Access.Scope
  alias Matara.Timesheets

  require Logger

  def fetch_or_create_timesheet(work_item) do
    with {:error, :not_found} <- Timesheets.fetch_timesheet(Scope.system(), work_item.id),
         do: Timesheets.create_timesheet(Scope.system(), work_item)
  end

  def turn_started(timesheet), do: tell(timesheet, &Timesheets.turn_started/3)
  def turn_ended(timesheet), do: tell(timesheet, &Timesheets.turn_ended/3)

  def workbench_wait_started(timesheet, reason),
    do: tell(timesheet, &Timesheets.workbench_wait_started(&1, &2, reason, &3))

  def workbench_wait_ended(timesheet), do: tell(timesheet, &Timesheets.workbench_wait_ended/3)

  defp tell(timesheet, write) do
    with {:error, reason} <- write.(Scope.system(), timesheet, DateTime.utc_now()),
         do: warn(timesheet, reason)
  rescue
    error -> warn(timesheet, error)
  end

  defp warn(timesheet, reason) do
    Logger.warning(
      "Could not write the Timesheet of #{timesheet.work_item_id}: #{inspect(reason)}"
    )
  end
end
