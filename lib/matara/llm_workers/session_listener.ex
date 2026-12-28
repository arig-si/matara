defmodule Matara.LlmWorkers.SessionListener do
  @moduledoc "Hears from Execution what happens in the session of an LLM Worker, keeps its Turns and tells Work when the Worker started and when it is gone."

  import Ecto.Query

  alias EventSourcing.EventHandler
  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Execution.Events.MessageWritten
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionLost
  alias Matara.Execution.Events.SessionRunning
  alias Matara.Execution.Events.SessionStarted
  alias Matara.LlmWorkers.InTurnMessage
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.Steps
  alias Matara.LlmWorkers.Timekeeping
  alias Matara.LlmWorkers.Turn
  alias Matara.Repo
  alias Matara.Work

  def handler do
    %EventHandler{
      name: "llm_workers",
      partition: Execution.partition_name(),
      decode: &{Execution.decode_event(&1), &1.stream_version},
      handle: &hear/1,
      max_failures: 10
    }
  end

  defp hear({%SessionStarted{} = started, version}) do
    with {:ok, llm_worker} <- create_llm_worker(started, version),
         :ok <- tell_work(started),
         do: Steps.take(llm_worker)
  end

  defp hear({event, version}) do
    with {:ok, llm_worker} <- record(event, version),
         :ok <- tell_work(event) do
      if llm_worker, do: keep_time_and_go_on(llm_worker, event), else: :ok
    end
  end

  defp keep_time_and_go_on(llm_worker, event) do
    with :ok <- Timekeeping.record(llm_worker, event), do: Steps.take(llm_worker)
  end

  defp create_llm_worker(%SessionStarted{} = started, version) do
    with {:ok, work_item} <- Work.fetch_work_item(started.work_item_id) do
      Repo.insert(
        %LlmWorker{
          work_item_id: work_item.id,
          work_order_id: work_item.work_order_id,
          harness_id: started.harness_id,
          heard: version,
          started_at: started.at
        },
        on_conflict: {:replace, [:harness_id]},
        conflict_target: :harness_id,
        returning: true
      )
    end
  end

  defp record(event, version) do
    Repo.transact(fn ->
      unheard =
        from llm_worker in LlmWorker,
          where: llm_worker.harness_id == ^event.harness_id and llm_worker.heard < ^version,
          select: llm_worker

      case Repo.update_all(unheard, set: [heard: version] ++ changes(event)) do
        {1, [llm_worker]} ->
          with {:ok, _turn} <- record_turn(llm_worker, event), do: {:ok, llm_worker}

        {0, []} ->
          {:ok, Repo.get_by(LlmWorker, harness_id: event.harness_id)}
      end
    end)
  end

  defp changes(%SessionLost{at: at}), do: [ended_at: at]
  defp changes(_event), do: []

  defp record_turn(llm_worker, %SessionRunning{at: at}),
    do: Repo.insert(%Turn{llm_worker_id: llm_worker.id, started_at: at})

  defp record_turn(llm_worker, %MessageWritten{text: text, at: at}),
    do: write_message(running_turn(llm_worker), text, at)

  defp record_turn(llm_worker, %SessionIdle{outcome: :done, text: text, at: at}),
    do: end_turn(running_turn(llm_worker), outcome: :done, closing_message: text, ended_at: at)

  defp record_turn(llm_worker, %SessionIdle{outcome: outcome, error: error, text: text, at: at}) do
    turn = running_turn(llm_worker)

    with {:ok, _message} <- write_message(turn, text, at),
         do: end_turn(turn, outcome: outcome, error: error, ended_at: at)
  end

  defp record_turn(_llm_worker, _event), do: {:ok, nil}

  defp running_turn(llm_worker) do
    Repo.one!(
      from turn in Turn, where: turn.llm_worker_id == ^llm_worker.id and is_nil(turn.ended_at)
    )
  end

  defp write_message(_turn, nil, _at), do: {:ok, nil}

  defp write_message(turn, text, at),
    do: Repo.insert(%InTurnMessage{turn_id: turn.id, text: text, written_at: at})

  defp end_turn(turn, changes), do: turn |> Ecto.Changeset.change(changes) |> Repo.update()

  defp tell_work(%SessionStarted{work_item_id: work_item_id, harness_id: harness_id}) do
    case Work.report_worker_started(Scope.system(), work_item_id, to_string(harness_id)) do
      {:ok, _work_order, _version} -> :ok
      {:error, {:rule, _no_longer_its_worker}} -> :ok
      error -> error
    end
  end

  defp tell_work(%SessionLost{work_item_id: work_item_id, harness_id: harness_id, reason: reason}) do
    with {:ok, _work_order, _version} <-
           Work.report_worker_gone(
             Scope.system(),
             work_item_id,
             to_string(harness_id),
             gone_because(reason)
           ),
         do: :ok
  end

  defp tell_work(_event), do: :ok

  defp gone_because(:not_resumed), do: "It stopped and could not go on where it was."
  defp gone_because(:workbench_gone), do: "Its place of work is gone."
end
