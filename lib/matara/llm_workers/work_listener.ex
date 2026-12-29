defmodule Matara.LlmWorkers.WorkListener do
  @moduledoc "Handles the events of Work: starts the Session of an assigned Worker, and takes the next step for the LLM Workers of a Work Order in which something changed."

  import Ecto.Query

  alias EventSourcing.EventHandler
  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.Prompts
  alias Matara.LlmWorkers.Steps
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.Events.WorkItemWorkerGone
  alias Matara.Work.Events.WorkItemWorkerStarted
  alias Matara.Work.Events.WorkOrderCreated

  @nothing_to_tell [
    WorkOrderCreated,
    WorkItemSpendReported,
    WorkItemWorkerStarted,
    WorkItemWorkerGone
  ]

  def handler do
    %EventHandler{
      name: "llm_workers",
      partition: Work.partition_name(),
      decode: &{Work.decode_event(&1), &1.stream_version},
      handle: &hear/1,
      max_failures: 10
    }
  end

  defp hear({%type{}, _version}) when type in @nothing_to_tell, do: :ok

  defp hear({event, version}) do
    with :ok <- Work.await_worker_wake(event.work_order_id, version), do: follow(event)
  end

  defp follow(%WorkItemWorkerAssigned{work_item_id: work_item_id, worker_reference: session_id}) do
    with {:ok, view} <- Work.fetch_worker_view(Scope.worker(work_item_id), work_item_id) do
      with {:error, :lost} <-
             Execution.start_session(Scope.system(), session_id, Prompts.system(view)),
           do: report_gone(work_item_id, session_id)
    end
  end

  defp follow(%{work_order_id: work_order_id}) do
    from(llm_worker in LlmWorker,
      where: llm_worker.work_order_id == ^work_order_id and is_nil(llm_worker.ended_at)
    )
    |> Repo.all()
    |> Enum.map(&Steps.take/1)
    |> Enum.find(:ok, &(&1 != :ok))
  end

  defp report_gone(work_item_id, session_id) do
    reason = "It was gone before it started."

    with {:ok, _work_order, _version} <-
           Work.report_worker_gone(Scope.system(), work_item_id, session_id, reason),
         do: :ok
  end
end
