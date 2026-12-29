defmodule Matara.LlmWorkers.SessionReader do
  @moduledoc "Reads from Execution where the session of an LLM Worker stands and what it wrote since the last read, keeps its Turns and tells Work when the Worker started and when it is gone."

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.LlmWorkers.InTurnMessage
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.Steps
  alias Matara.LlmWorkers.Timekeeping
  alias Matara.LlmWorkers.Turn
  alias Matara.Repo
  alias Matara.Work

  def unfinished do
    from(llm_worker in LlmWorker,
      where: is_nil(llm_worker.ended_at),
      select: llm_worker.harness_id
    )
    |> Repo.all()
    |> Enum.map(&to_string/1)
    |> Enum.concat(Work.list_worker_references(Scope.system()))
    |> Enum.uniq()
  end

  def catch_up(harness_id) do
    llm_worker = Repo.get_by(LlmWorker, harness_id: harness_id)
    heard = if llm_worker, do: llm_worker.heard, else: 0

    case Execution.fetch_harness(Scope.system(), harness_id, heard) do
      {:ok, harness} -> catch_up(llm_worker, harness)
      {:error, :not_found} -> :ok
    end
  end

  defp catch_up(nil, %{session_started_at: nil, state: :lost} = harness), do: tell_gone(harness)
  defp catch_up(nil, %{session_started_at: nil}), do: :ok

  defp catch_up(nil, harness) do
    with :ok <- tell_started(harness),
         {:ok, llm_worker} <- create_llm_worker(harness),
         do: catch_up(llm_worker, harness)
  end

  defp catch_up(%{heard: heard} = llm_worker, %{version: heard}), do: Steps.take(llm_worker)

  defp catch_up(llm_worker, harness) do
    with :ok <- if(harness.state == :lost, do: tell_gone(harness), else: :ok),
         {:ok, {llm_worker, times}} <- record(llm_worker, harness),
         :ok <- Timekeeping.record(llm_worker, times),
         do: Steps.take(llm_worker)
  end

  defp create_llm_worker(harness) do
    with {:ok, work_item} <- Work.fetch_work_item(harness.work_item_id) do
      Repo.insert(%LlmWorker{
        work_item_id: work_item.id,
        work_order_id: work_item.work_order_id,
        harness_id: harness.id,
        heard: 0,
        started_at: harness.session_started_at
      })
    end
  end

  defp record(llm_worker, harness) do
    Repo.transact(fn ->
      unheard =
        from l in LlmWorker,
          where: l.id == ^llm_worker.id and l.heard == ^llm_worker.heard,
          select: l

      case Repo.update_all(unheard, set: [heard: harness.version, ended_at: harness.lost_at]) do
        {1, [llm_worker]} -> {:ok, {llm_worker, record_turns(llm_worker, harness)}}
        {0, []} -> {:error, :stale}
      end
    end)
  end

  defp record_turns(llm_worker, harness) do
    texts = Enum.group_by(harness.messages, & &1.run)

    llm_worker
    |> running_turns()
    |> Enum.concat(Map.keys(texts))
    |> Enum.concat(if harness.runs > 0, do: [harness.runs], else: [])
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(&record_turn(llm_worker, harness, &1, Map.get(texts, &1, [])))
  end

  defp running_turns(llm_worker) do
    Repo.all(
      from turn in Turn,
        where: turn.llm_worker_id == ^llm_worker.id and is_nil(turn.ended_at),
        select: turn.number
    )
  end

  defp record_turn(llm_worker, harness, number, texts) do
    {turn, started} = find_or_start_turn(llm_worker, harness, number, texts)
    ending = if turn.ended_at, do: nil, else: ending(harness, number)
    {closing, in_turn} = Enum.split_with(texts, &closing?(&1, ending))

    for %{text: text, written_at: at} <- in_turn,
        do: Repo.insert!(%InTurnMessage{turn_id: turn.id, text: text, written_at: at})

    started ++ end_turn(turn, ending, closing)
  end

  defp find_or_start_turn(llm_worker, harness, number, texts) do
    if turn = Repo.get_by(Turn, llm_worker_id: llm_worker.id, number: number) do
      {turn, []}
    else
      at = started_at(harness, number, texts)
      turn = Repo.insert!(%Turn{llm_worker_id: llm_worker.id, number: number, started_at: at})
      {turn, [started: at]}
    end
  end

  defp started_at(%{runs: number, running_at: at}, number, _texts), do: at
  defp started_at(_harness, _overtaken, [%{written_at: at} | _texts]), do: at

  defp ending(%{runs: number, outcome: nil}, number), do: nil

  defp ending(%{runs: number} = harness, number),
    do: %{outcome: harness.outcome, error: harness.error, ended_at: harness.idle_at}

  defp ending(harness, _overtaken), do: %{outcome: nil, ended_at: harness.running_at}

  defp closing?(%{final: true}, %{outcome: outcome}) when outcome in [:done, nil], do: true
  defp closing?(_text, _ending), do: false

  defp end_turn(_turn, nil, []), do: []

  defp end_turn(turn, ending, closing) do
    closing_message = Enum.find_value(closing, & &1.text)

    turn
    |> Ecto.Changeset.change(Map.put(ending, :closing_message, closing_message))
    |> Repo.update!()

    [ended: ending.ended_at]
  end

  defp tell_started(harness) do
    case Work.report_worker_started(Scope.system(), harness.work_item_id, to_string(harness.id)) do
      {:ok, _work_order, _version} -> :ok
      {:error, {:rule, _no_longer_its_worker}} -> :ok
      error -> error
    end
  end

  defp tell_gone(harness) do
    with {:ok, _work_order, _version} <-
           Work.report_worker_gone(
             Scope.system(),
             harness.work_item_id,
             to_string(harness.id),
             gone_because(harness.lost_because)
           ),
         do: :ok
  end

  defp gone_because(:not_resumed), do: "It stopped and could not go on where it was."
  defp gone_because(:workbench_gone), do: "Its place of work is gone."
end
