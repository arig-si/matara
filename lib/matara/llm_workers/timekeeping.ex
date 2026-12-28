defmodule Matara.LlmWorkers.Timekeeping do
  @moduledoc "Tells Timesheets when an LLM Worker is in a Turn."

  alias Matara.Access.Scope
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionRunning
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.Timesheets

  def record(%LlmWorker{} = llm_worker, %SessionRunning{at: at}),
    do: write(llm_worker, &Timesheets.turn_started(Scope.system(), &1, at))

  def record(%LlmWorker{} = llm_worker, %SessionIdle{at: at}),
    do: write(llm_worker, &Timesheets.turn_ended(Scope.system(), &1, at))

  def record(%LlmWorker{}, _event), do: :ok

  defp write(llm_worker, write) do
    with {:ok, timesheet} <-
           Timesheets.fetch_timesheet(Scope.system(), llm_worker.work_item_id),
         do: write.(timesheet)
  end
end
