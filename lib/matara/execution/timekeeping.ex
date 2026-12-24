defmodule Matara.Execution.Timekeeping do
  @moduledoc "Tells Timesheets when the agent of a Work Item works and when it waits for a Workbench."

  alias Matara.Access.Scope
  alias Matara.Timesheets

  require Logger

  def turn_started(work_order_id, work_item_id),
    do: tell(work_item_id, &Timesheets.turn_started(&1, work_order_id, &2, &3))

  def turn_ended(work_item_id), do: tell(work_item_id, &Timesheets.turn_ended/3)

  def workbench_wait_started(work_order_id, work_item_id, reason),
    do: tell(work_item_id, &Timesheets.workbench_wait_started(&1, work_order_id, &2, reason, &3))

  def workbench_wait_ended(work_item_id),
    do: tell(work_item_id, &Timesheets.workbench_wait_ended/3)

  defp tell(work_item_id, write) do
    with {:error, reason} <- write.(Scope.system(), work_item_id, DateTime.utc_now()),
         do: warn(work_item_id, reason)
  rescue
    error -> warn(work_item_id, error)
  end

  defp warn(work_item_id, reason) do
    Logger.warning("Could not write the Timesheet of #{work_item_id}: #{inspect(reason)}")
  end
end
