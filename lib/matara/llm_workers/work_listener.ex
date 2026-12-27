defmodule Matara.LlmWorkers.WorkListener do
  @moduledoc "Hears from Work that a Work Item needs a Worker, and that something happened to a Work Item an LLM Worker has."

  import Ecto.Query

  alias EventSourcing.EventHandler
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.Preparation
  alias Matara.LlmWorkers.Steps
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.Events.WorkOrderCreated

  @own_echoes [WorkItemSpendReported, WorkItemWorkerAssigned]

  def handler do
    %EventHandler{
      name: "llm_workers",
      partition: Work.partition_name(),
      decode: &{Work.decode_event(&1), &1.stream_version},
      handle: &hear/1,
      max_failures: 10
    }
  end

  defp hear({%type{}, _version}) when type in [WorkOrderCreated | @own_echoes], do: :ok

  defp hear({event, version}) do
    with :ok <- Work.await_worker_wake(event.work_order_id, version), do: follow(event)
  end

  defp follow(%WorkItemCreated{work_item_id: work_item_id}) do
    with {:ok, work_item} <- Work.fetch_work_item(work_item_id) do
      case Preparation.assign_llm_worker(work_item) do
        {:ok, llm_worker} -> Steps.take(llm_worker)
        {:ended, llm_worker} -> Steps.close(llm_worker)
        error -> error
      end
    end
  end

  defp follow(event) do
    from(llm_worker in LlmWorker,
      where: llm_worker.work_order_id == ^event.work_order_id and llm_worker.state != :ended
    )
    |> Repo.all()
    |> Enum.map(&Steps.take/1)
    |> Enum.find(:ok, &(&1 != :ok))
  end
end
