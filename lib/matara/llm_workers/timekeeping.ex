defmodule Matara.LlmWorkers.Timekeeping do
  @moduledoc "Tells Timesheets when an LLM Worker is in a Turn and when it waits for a Workbench."

  alias Matara.Access.Scope
  alias Matara.Execution.Events.SessionBusy
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.WorkbenchPlaced
  alias Matara.Execution.Events.WorkbenchWaitStarted
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.Timesheets

  def record(%LlmWorker{} = llm_worker, event) do
    {:ok, timesheet} = Timesheets.fetch_timesheet(Scope.system(), llm_worker.work_item_id)
    write(timesheet, event)
  end

  defp write(timesheet, %WorkbenchWaitStarted{reason: reason, at: at}),
    do: Timesheets.workbench_wait_started(Scope.system(), timesheet, reason, at)

  defp write(timesheet, %WorkbenchPlaced{at: at}),
    do: Timesheets.workbench_wait_ended(Scope.system(), timesheet, at)

  defp write(timesheet, %SessionBusy{at: at}),
    do: Timesheets.turn_started(Scope.system(), timesheet, at)

  defp write(timesheet, %SessionIdle{at: at}),
    do: Timesheets.turn_ended(Scope.system(), timesheet, at)

  defp write(timesheet, %SessionClosed{at: at}) do
    with :ok <- Timesheets.workbench_wait_ended(Scope.system(), timesheet, at),
         do: Timesheets.turn_ended(Scope.system(), timesheet, at)
  end

  defp write(_timesheet, _event), do: :ok
end
