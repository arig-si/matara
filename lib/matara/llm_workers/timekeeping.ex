defmodule Matara.LlmWorkers.Timekeeping do
  @moduledoc "Reports to Timesheets when a Turn of an LLM Worker starts and ends."

  alias Matara.Access.Scope
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.Timesheets

  def record(%LlmWorker{}, []), do: :ok

  def record(%LlmWorker{} = llm_worker, times) do
    with {:ok, timesheet} <- Timesheets.fetch_timesheet(Scope.system(), llm_worker.work_item_id) do
      times
      |> Enum.map(&write(timesheet, &1))
      |> Enum.find(:ok, &(&1 != :ok))
    end
  end

  defp write(timesheet, {:started, at}),
    do: Timesheets.turn_started(Scope.system(), timesheet, at)

  defp write(timesheet, {:ended, at}), do: Timesheets.turn_ended(Scope.system(), timesheet, at)
end
